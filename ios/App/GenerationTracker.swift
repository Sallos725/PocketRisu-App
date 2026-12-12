import ActivityKit
import Foundation
import UIKit
import UserNotifications

/// Turns the page's generation events into a Live Activity (Lock Screen,
/// Dynamic Island), keeps the app awake meanwhile, provides subtle haptics,
/// and notifies when an answer finishes while the app is in the background.
@MainActor
final class GenerationTracker {
    static let shared = GenerationTracker()

    private struct Tracked {
        let token = UUID()
        let attributes: GenerationAttributes
        var activity: Activity<GenerationAttributes>?
        var state: GenerationAttributes.ContentState
        var recovering: Bool = false
        var firstTextAt: Date?
        var lastWritingSpeed: Int?
        var lastPushed: Date
        var lastEvent: Date
    }

    private var tracked: [String: Tracked] = [:]
    private var pendingPush: [String: Task<Void, Never>] = [:]
    private var updateTasks: [String: Task<Void, Never>] = [:]
    private var watchdog: Timer?
    private var pollTimer: Timer?
    private var recoveryTask: Task<Void, Never>?
    private var stopObserver: NSObjectProtocol?
    private var rerollObserver: NSObjectProtocol?
    private var queuedOpenChatJobId: String?
    private var queuedOpenChar: (chaId: String, chatId: String)?

    var onStopRequested: ((String) -> Void)?
    var onRerollRequested: ((String) -> Void)?
    var onOpenChatRequested: ((String) -> Void)? {
        didSet {
            if let jobId = queuedOpenChatJobId, let handler = onOpenChatRequested {
                queuedOpenChatJobId = nil
                handler(jobId)
            }
        }
    }
    var onOpenCharRequested: ((String, String) -> Void)? {
        didSet {
            if let pending = queuedOpenChar, let handler = onOpenCharRequested {
                queuedOpenChar = nil
                handler(pending.chaId, pending.chatId)
            }
        }
    }
    /// Native heartbeat that nudges the WebView to emit fresh progress even when
    /// WebKit throttles in-page JS timers in the background.
    var onPollRequested: (() -> Void)?

    static var isShowThoughtPreviewEnabled: Bool {
        UserDefaults.standard.object(forKey: "show_thought_preview") as? Bool ?? true
    }

    // MARK: Live Diagnostics (used by QuickUtilityOverlay)

    var activeCount: Int { tracked.count }

    var primaryActivePhase: GenerationAttributes.ContentState.Phase? {
        tracked.values.sorted(by: { $0.lastEvent > $1.lastEvent }).first?.state.phase
    }

    var activePhaseSummary: String {
        guard let first = tracked.values.sorted(by: { $0.lastEvent > $1.lastEvent }).first else {
            return "대기 중"
        }
        switch first.state.phase {
        case .preparing: return "준비 중"
        case .memory: return "메모리 처리"
        case .waiting: return "응답 대기"
        case .thinking: return "추론중"
        case .tool: return first.state.toolName.isEmpty ? "도구 호출" : "도구 (\(first.state.toolName))"
        case .writing: return "응답 생성중"
        case .extras: return "후처리 중"
        case .reconnecting: return "재연결 중"
        case .done: return "응답 완료"
        case .failed: return "생성 실패"
        case .stopped: return "중지됨"
        }
    }

    /// No event from the page for this long (it stayed frozen, or reloaded and
    /// never picked the job up again): give up on that job.
    private let staleAfter: TimeInterval = 30 * 60
    /// Grace period to keep audio keep-alive & Live Activity alive while a
    /// terminated web process reloads and re-attaches to its server job.
    private let recoveryGrace: TimeInterval = 25
    /// With `NSSupportsLiveActivitiesFrequentUpdates`, 1 s keeps the Dynamic
    /// Island responsive in the background without flooding ActivityKit.
    private let minPushInterval: TimeInterval = 1.0
    /// Keep finished (`done`/`failed`) Live Activities visible so the user can tap
    /// Reroll / Retry from the Lock Screen or Dynamic Island.
    private let finishedDismissalDelay: TimeInterval = 2 * 60
    /// Hard byte cap for avatar thumbnails embedded in `GenerationAttributes`
    /// to keep total ActivityKit payload safely under the 4 KB limit.
    private static let maxAvatarBytes = 1800

    private init() {
        stopObserver = NotificationCenter.default.addObserver(
            forName: .pocketRisuStopRequested,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let jobId = note.userInfo?["jobId"] as? String, !jobId.isEmpty else { return }
            MainActor.assumeIsolated { self?.onStopRequested?(jobId) }
        }
        rerollObserver = NotificationCenter.default.addObserver(
            forName: .pocketRisuRerollRequested,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let jobId = note.userInfo?["jobId"] as? String, !jobId.isEmpty else { return }
            MainActor.assumeIsolated { self?.onRerollRequested?(jobId) }
        }
    }

    // MARK: Events from the page

    func handle(_ body: [String: Any]) {
        guard let type = body["type"] as? String else { return }
        if type == "recent-chats" {
            // Forwarded by Bridge v2.1; iOS widgets query `/api/widget/recent` directly
            // via AppIntentConfiguration without App Groups.
            return
        }
        guard let jobId = body["jobId"] as? String, !jobId.isEmpty else { return }
        switch type {
        case "start":
            start(jobId: jobId,
                  title: body["title"] as? String ?? "",
                  model: body["model"] as? String ?? "",
                  stage: Self.intValue(body["stage"]) ?? 0,
                  avatarBase64: body["avatar"] as? String)
        case "progress":
            progress(jobId: jobId,
                     chars: Self.intValue(body["chars"]) ?? 0,
                     preview: body["preview"] as? String ?? "",
                     thinking: body["thinking"] as? Bool ?? false,
                     extras: body["extras"] as? Bool ?? false,
                     stage: Self.intValue(body["stage"]) ?? 0,
                     explicitPhase: body["phase"] as? String,
                     liveModel: body["model"] as? String,
                     thoughtChars: Self.intValue(body["thoughtChars"]),
                     thoughtPreview: body["thoughtPreview"] as? String,
                     countUnit: body["countUnit"] as? String,
                     speed: Self.intValue(body["speed"]),
                     toolName: body["toolName"] as? String,
                     retryInfo: body["retryInfo"] as? String)
        case "end":
            let phase: GenerationAttributes.ContentState.Phase
            switch body["status"] as? String {
            case "done": phase = .done
            case "stopped": phase = .stopped
            default: phase = .failed
            }
            finish(jobId: jobId, phase: phase,
                   chars: Self.intValue(body["chars"]),
                   preview: body["preview"] as? String,
                   thoughtChars: Self.intValue(body["thoughtChars"]),
                   countUnit: body["countUnit"] as? String)
        default:
            break
        }
    }

    /// Live Activities outlive the app: one still running at launch belongs to
    /// a page that died with the previous process. A finished one is left to
    /// its own dismissal.
    func endLeftovers() {
        for activity in Activity<GenerationAttributes>.activities
        where activity.activityState == .active && !activity.content.state.isFinished {
            var state = activity.content.state
            state.phase = .stopped
            state.endedAt = Date()
            Task { await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .immediate) }
        }
    }

    /// The page's web process died: keep audio keep-alive and the Live Activity
    /// alive briefly while the reloaded page picks up any server-side job, so
    /// iOS does not suspend the reload or block Activity.request in the background.
    func pageWasLost(allowRecovery: Bool = true) {
        if !allowRecovery || tracked.isEmpty {
            recoveryTask?.cancel()
            recoveryTask = nil
            for jobId in Array(tracked.keys) {
                end(jobId: jobId, finalState: nil)
            }
            return
        }
        let now = Date()
        for jobId in Array(tracked.keys) {
            guard var t = tracked[jobId] else { continue }
            t.recovering = true
            t.state.phase = .reconnecting
            t.lastEvent = now
            tracked[jobId] = t
            push(jobId)
        }
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.recoveryGrace ?? 25) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            for (jobId, t) in self.tracked where t.recovering {
                self.end(jobId: jobId, finalState: nil)
            }
        }
    }

    /// Called when the app returns to the foreground: if a job started in the
    /// background when iOS refused Activity.request(), create its Live Activity now.
    func ensureLiveActivitiesIfNeeded() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        for (jobId, var t) in tracked where t.activity == nil && !t.state.isFinished {
            do {
                t.activity = try Activity.request(attributes: t.attributes,
                                                  content: .init(state: t.state, staleDate: nil),
                                                  pushType: nil)
                t.lastPushed = Date()
                tracked[jobId] = t
            } catch {
                NSLog("[Generation] deferred Live Activity refused: \(error)")
            }
        }
    }

    func openChat(jobId: String) {
        guard !jobId.isEmpty else { return }
        if let handler = onOpenChatRequested {
            handler(jobId)
        } else {
            queuedOpenChatJobId = jobId
        }
    }

    func openChar(chaId: String, chatId: String) {
        guard !chaId.isEmpty || !chatId.isEmpty else { return }
        if let handler = onOpenCharRequested {
            handler(chaId, chatId)
        } else {
            queuedOpenChar = (chaId, chatId)
        }
    }

    /// Immediately propagates Live Activity display preference changes (e.g. from QuickUtilityOverlay).
    func refreshLiveActivityPreferences() {
        let showThought = Self.isShowThoughtPreviewEnabled
        for jobId in Array(tracked.keys) {
            guard var t = tracked[jobId], t.state.showThoughtPreview != showThought else { continue }
            t.state.showThoughtPreview = showThought
            tracked[jobId] = t
            push(jobId)
        }
    }

    // MARK: - Lifecycle

    private func start(jobId: String, title: String, model: String, stage: Int = 0, avatarBase64: String? = nil) {
        if var existing = tracked[jobId] {
            guard existing.recovering else { return }
            existing.recovering = false
            existing.state.phase = Self.phaseFor(
                explicitPhase: nil,
                stage: stage,
                chars: existing.state.chars,
                thinking: false,
                extras: false
            )
            existing.state.retryInfo = ""
            existing.lastEvent = Date()
            tracked[jobId] = existing
            push(jobId)
            if !tracked.values.contains(where: \.recovering) {
                recoveryTask?.cancel()
                recoveryTask = nil
            }
            return
        }
        let initialPhase = Self.phaseFor(explicitPhase: nil, stage: stage, chars: 0, thinking: false, extras: false)
        let state = GenerationAttributes.ContentState(
            phase: initialPhase,
            chars: 0,
            charsPerSec: nil,
            preview: "",
            endedAt: nil,
            thoughtPreview: "",
            showThoughtPreview: Self.isShowThoughtPreviewEnabled
        )
        let avatarData = Self.sanitizeAvatar(avatarBase64)
        let attributes = GenerationAttributes(
            jobId: jobId,
            title: String(title.prefix(48)),
            model: model.isEmpty ? "PocketRisu" : String(model.prefix(48)),
            startedAt: Date(),
            avatarData: avatarData
        )
        var activity: Activity<GenerationAttributes>?
        if ActivityAuthorizationInfo().areActivitiesEnabled {
            do {
                activity = try Activity.request(attributes: attributes,
                                                content: .init(state: state, staleDate: nil),
                                                pushType: nil)
            } catch {
                NSLog("[Generation] Live Activity refused: \(error)")
            }
        }
        tracked[jobId] = Tracked(attributes: attributes, activity: activity, state: state, lastPushed: Date(), lastEvent: Date())
        KeepAlive.shared.start()
        startWatchdog()
        startPollTimer()
    }

    private func progress(
        jobId: String,
        chars: Int,
        preview: String,
        thinking: Bool,
        extras: Bool,
        stage: Int = 0,
        explicitPhase: String? = nil,
        liveModel: String? = nil,
        thoughtChars: Int? = nil,
        thoughtPreview: String? = nil,
        countUnit: String? = nil,
        speed: Int? = nil,
        toolName: String? = nil,
        retryInfo: String? = nil
    ) {
        guard var t = tracked[jobId] else { return }
        let now = Date()
        let wasRecovering = t.recovering
        t.recovering = false
        t.lastEvent = now

        let safeChars = max(0, chars)
        if safeChars > 0 && t.firstTextAt == nil { t.firstTextAt = now }
        t.state.chars = safeChars
        t.state.preview = Self.clip(preview)
        t.state.showThoughtPreview = Self.isShowThoughtPreviewEnabled

        if let thoughtChars, thoughtChars >= 0 {
            t.state.thoughtChars = max(t.state.thoughtChars, thoughtChars)
        }
        if let countUnit, (countUnit == "tokens" || countUnit == "chars") {
            t.state.countUnit = countUnit
        }
        if let liveModel, !liveModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            t.state.liveModel = String(liveModel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        }
        if let speed, speed > 0 {
            t.state.speed = speed
        } else if speed == 0 {
            t.state.speed = nil
        }

        let previousPhase = t.state.phase
        let previousToolName = t.state.toolName
        let previousRetryInfo = t.state.retryInfo
        let phase = Self.phaseFor(
            explicitPhase: explicitPhase,
            stage: stage,
            chars: safeChars,
            thinking: thinking,
            extras: extras
        )
        t.state.phase = phase

        if phase == .thinking {
            if let thoughtPreview {
                let clipped = Self.clipThoughtPreview(thoughtPreview)
                if !clipped.isEmpty {
                    t.state.thoughtPreview = clipped
                }
            }
        } else {
            t.state.thoughtPreview = ""
        }

        if phase == .tool {
            let trimmedTool = (toolName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            t.state.toolName = String(trimmedTool.prefix(48))
        } else {
            t.state.toolName = ""
        }

        if phase == .reconnecting {
            let trimmedRetry = (retryInfo ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            t.state.retryInfo = String(trimmedRetry.prefix(32))
        } else {
            t.state.retryInfo = ""
        }

        if phase == .writing, let first = t.firstTextAt {
            let elapsed = now.timeIntervalSince(first)
            if elapsed >= 1.5 {
                let cps = Int(Double(safeChars) / elapsed)
                t.state.charsPerSec = cps > 0 ? cps : nil
            }
            if let spd = t.state.effectiveSpeed {
                t.lastWritingSpeed = spd
            }
        } else {
            t.state.charsPerSec = nil
        }

        tracked[jobId] = t
        if wasRecovering && !tracked.values.contains(where: \.recovering) {
            recoveryTask?.cancel()
            recoveryTask = nil
        }

        let phaseChanged = phase != previousPhase
        if phaseChanged {
            triggerTransitionHaptic(from: previousPhase, to: phase)
        }

        let metadataChanged = (phase == .tool && t.state.toolName != previousToolName)
            || (phase == .reconnecting && t.state.retryInfo != previousRetryInfo)
        let briefMemoryExit = previousPhase == .memory && phase == .preparing
        schedulePush(jobId, immediate: (phaseChanged && !briefMemoryExit) || metadataChanged,
                     coalesceDelay: briefMemoryExit ? 0.15 : nil)
    }

    private static func phaseFor(
        explicitPhase: String?,
        stage: Int,
        chars: Int,
        thinking: Bool,
        extras: Bool
    ) -> GenerationAttributes.ContentState.Phase {
        if let raw = explicitPhase?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty,
           let parsed = GenerationAttributes.ContentState.Phase(rawValue: raw),
           !parsed.isTerminal {
            return parsed
        }
        if extras || stage == 4 { return .extras }
        if chars > 0 { return .writing }
        if thinking { return .thinking }
        if stage == 3 { return .waiting }
        if stage == 2 { return .memory }
        if stage == 1 { return .preparing }
        return .waiting
    }

    private func finish(
        jobId: String,
        phase: GenerationAttributes.ContentState.Phase,
        chars: Int?,
        preview: String?,
        thoughtChars: Int? = nil,
        countUnit: String? = nil
    ) {
        guard var t = tracked[jobId] else { return }
        t.state.phase = phase
        if let chars { t.state.chars = max(0, chars) }
        if let preview { t.state.preview = Self.clip(preview) }
        if let thoughtChars, thoughtChars >= 0 {
            t.state.thoughtChars = max(t.state.thoughtChars, thoughtChars)
        }
        if let countUnit, (countUnit == "tokens" || countUnit == "chars") {
            t.state.countUnit = countUnit
        }
        t.state.toolName = ""
        t.state.retryInfo = ""
        t.state.thoughtPreview = ""
        let endedAt = Date()
        t.state.endedAt = endedAt
        if phase == .done, t.state.effectiveSpeed == nil, t.state.chars > 0 {
            if let lastSpeed = t.lastWritingSpeed, lastSpeed > 0 {
                t.state.charsPerSec = lastSpeed
            } else {
                let startRef = t.firstTextAt ?? t.attributes.startedAt
                let elapsed = max(1.0, endedAt.timeIntervalSince(startRef))
                let avg = Int((Double(t.state.chars) / elapsed).rounded())
                if avg > 0 { t.state.charsPerSec = avg }
            }
        }
        tracked[jobId] = t

        if UIApplication.shared.applicationState == .active {
            triggerCompletionHaptic(for: phase)
        } else {
            notify(phase: phase, attributes: t.attributes, state: t.state)
        }
        end(jobId: jobId, finalState: t.state)
    }

    private func end(jobId: String, finalState: GenerationAttributes.ContentState?) {
        guard let t = tracked.removeValue(forKey: jobId) else { return }
        pendingPush.removeValue(forKey: jobId)?.cancel()
        let previousUpdate = updateTasks.removeValue(forKey: jobId)
        if let activity = t.activity {
            let state = finalState ?? {
                var s = t.state
                s.phase = .stopped
                s.endedAt = Date()
                return s
            }()
            // Keep done/failed Live Activities visible briefly so the user can tap
            // Reroll / Retry directly from Lock Screen or Dynamic Island.
            let policy: ActivityUIDismissalPolicy = (state.phase == .done || state.phase == .failed)
                ? .after(Date().addingTimeInterval(finishedDismissalDelay))
                : .immediate
            Task {
                _ = await previousUpdate?.value
                await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: policy)
            }
        }
        if tracked.isEmpty {
            KeepAlive.shared.stop()
            watchdog?.invalidate()
            watchdog = nil
            pollTimer?.invalidate()
            pollTimer = nil
            recoveryTask?.cancel()
            recoveryTask = nil
        } else if !tracked.values.contains(where: \.recovering) {
            recoveryTask?.cancel()
            recoveryTask = nil
        }
    }

    // MARK: - Haptics

    private var hapticsAllowed: Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        return UserDefaults.standard.object(forKey: "haptics_enabled") as? Bool ?? true
    }

    private func triggerTransitionHaptic(
        from previous: GenerationAttributes.ContentState.Phase,
        to next: GenerationAttributes.ContentState.Phase
    ) {
        guard hapticsAllowed else { return }
        if (previous == .thinking || previous == .tool) && next == .writing {
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.prepare()
            generator.impactOccurred()
        } else if next == .tool {
            let generator = UIImpactFeedbackGenerator(style: .soft)
            generator.prepare()
            generator.impactOccurred()
        }
    }

    private func triggerCompletionHaptic(for phase: GenerationAttributes.ContentState.Phase) {
        guard hapticsAllowed else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        switch phase {
        case .done:
            generator.notificationOccurred(.success)
        case .failed:
            generator.notificationOccurred(.error)
        default:
            break
        }
    }

    // MARK: - Live Activity Push & Watchdog

    private func schedulePush(_ jobId: String, immediate: Bool = false, coalesceDelay: TimeInterval? = nil) {
        guard let t = tracked[jobId], t.activity != nil else { return }
        if immediate {
            pendingPush.removeValue(forKey: jobId)?.cancel()
            push(jobId)
            return
        }
        let wait: TimeInterval
        if let coalesceDelay {
            pendingPush.removeValue(forKey: jobId)?.cancel()
            wait = coalesceDelay
        } else {
            wait = t.lastPushed.addingTimeInterval(minPushInterval).timeIntervalSinceNow
            if wait <= 0 {
                pendingPush.removeValue(forKey: jobId)?.cancel()
                push(jobId)
                return
            }
            if pendingPush[jobId] != nil { return }
        }
        let token = t.token
        pendingPush[jobId] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.pendingPush.removeValue(forKey: jobId)
            guard self.tracked[jobId]?.token == token else { return }
            self.push(jobId)
        }
    }

    private func push(_ jobId: String) {
        guard var t = tracked[jobId], let activity = t.activity else { return }
        t.lastPushed = Date()
        tracked[jobId] = t
        let state = t.state
        let previous = updateTasks[jobId]
        updateTasks[jobId] = Task {
            _ = await previous?.value
            await activity.update(.init(state: state, staleDate: nil))
        }
    }

    private func startWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Date()
                for (jobId, t) in self.tracked where now.timeIntervalSince(t.lastEvent) > self.staleAfter {
                    self.end(jobId: jobId, finalState: nil)
                }
            }
        }
    }

    private func startPollTimer() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.tracked.isEmpty else { return }
                self.onPollRequested?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    // MARK: - Background Notification

    private func notify(
        phase: GenerationAttributes.ContentState.Phase,
        attributes: GenerationAttributes?,
        state: GenerationAttributes.ContentState
    ) {
        let content = UNMutableNotificationContent()
        let statusLabel: String
        switch phase {
        case .done: statusLabel = "응답 완료"
        case .failed: statusLabel = "생성 실패"
        default: return
        }
        let charTitle = attributes?.title ?? ""
        content.title = charTitle.isEmpty ? statusLabel : "\(charTitle) · \(statusLabel)"
        var subParts: [String] = []
        let model = !state.liveModel.isEmpty ? state.liveModel : (attributes?.model ?? "")
        if !model.isEmpty { subParts.append(model) }
        if state.chars > 0 { subParts.append("\(state.chars.formatted())\(state.unitSuffix)") }
        content.subtitle = subParts.joined(separator: " · ")
        let tail = Self.flatten(state.preview)
        content.body = tail.isEmpty ? "탭해서 확인하세요." : String(tail.suffix(160))
        content.sound = .default
        if let jobId = attributes?.jobId, !jobId.isEmpty {
            content.userInfo = ["jobId": jobId]
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Payload Sanitizers

    private static func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let d = raw as? Double, d.isFinite { return Int(d.rounded()) }
        if let n = raw as? NSNumber { return n.intValue }
        return nil
    }

    /// Decodes a base64 (or data-URL) avatar thumbnail and enforces the ≤ 1800 byte
    /// budget so ActivityKit never rejects the Live Activity payload.
    private static func sanitizeAvatar(_ raw: String?) -> Data? {
        guard let raw, !raw.isEmpty else { return nil }
        let cleaned: String
        if let comma = raw.firstIndex(of: ","), raw[..<comma].lowercased().hasPrefix("data:") {
            cleaned = String(raw[raw.index(after: comma)...])
        } else {
            cleaned = raw
        }
        guard let decoded = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
              !decoded.isEmpty,
              let image = UIImage(data: decoded) else {
            return nil
        }
        if decoded.count <= maxAvatarBytes {
            return decoded
        }
        // Re-encode to 48×48 JPEG at descending quality until it fits the budget.
        let targetSize = CGSize(width: 48, height: 48)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        for quality in [CGFloat(0.6), 0.45, 0.3, 0.18] {
            if let jpeg = resized.jpegData(compressionQuality: quality), jpeg.count <= maxAvatarBytes {
                return jpeg
            }
        }
        return nil
    }

    /// Keeps the Live Activity payload well under the 4 KB limit.
    private static func clip(_ s: String) -> String {
        String(s.suffix(180))
    }

    private static func clipThoughtPreview(_ s: String) -> String {
        let flattened = flatten(s)
        guard !flattened.isEmpty else { return "" }
        return String(flattened.suffix(120))
    }

    private static func flatten(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s*\\n\\s*", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension GenerationAttributes.ContentState.Phase {
    var isTerminal: Bool { self == .done || self == .failed || self == .stopped }
}
