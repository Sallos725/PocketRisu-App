import AppKit
import Foundation
import SwiftUI
import UserNotifications

/// Unified ADR 0001 / 0003 generation phase for macOS UI, MenuBarExtra, and notifications.
enum MacGenerationPhase: String, Codable, Hashable, CaseIterable {
    /// Stage 1 (#60A5FA blue): prompt / lorebook preparation.
    case preparing
    /// Stage 2 (#DB2777 rose): memory processing (HypaV3).
    case memory
    /// Stage 3 (#34D399 emerald): model request created, no answer bytes yet.
    case waiting
    /// Stage 3 (#F6AD55 amber): reasoning / thought deltas arriving.
    case thinking
    /// Stage 3 (#A78BFA violet): tool / function call in progress.
    case tool
    /// Stage 3 (#34D399 emerald): answer text is arriving.
    case writing
    /// Stage 4 (#8B5CF6 purple): post-processing (Lightboard modules, scripts).
    case extras
    /// Reconnecting / upstream retry.
    case reconnecting
    case done
    case failed
    case stopped

    var isTerminal: Bool {
        self == .done || self == .failed || self == .stopped
    }

    var isActive: Bool {
        !isTerminal
    }

    /// 1..4 pipeline stage for the 4-stage progress bar.
    var pipelineStage: Int {
        switch self {
        case .preparing: return 1
        case .memory: return 2
        case .waiting, .thinking, .tool, .writing, .reconnecting: return 3
        case .extras, .done: return 4
        case .failed, .stopped: return 0
        }
    }

    /// Exact ADR 0001 / 0003 phase accent color.
    var color: Color {
        switch self {
        case .preparing:    return Color(red: 0.376, green: 0.647, blue: 0.980) // #60A5FA
        case .memory:       return Color(red: 0.859, green: 0.153, blue: 0.467) // #DB2777
        case .waiting:      return Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399
        case .thinking:     return Color(red: 0.965, green: 0.678, blue: 0.333) // #F6AD55
        case .tool:         return Color(red: 0.655, green: 0.545, blue: 0.980) // #A78BFA
        case .writing:      return Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399
        case .extras:       return Color(red: 0.545, green: 0.361, blue: 0.965) // #8B5CF6
        case .reconnecting: return Color(red: 0.961, green: 0.620, blue: 0.043) // #F59E0B
        case .done:         return Color(red: 0.133, green: 0.773, blue: 0.369) // #22C55E
        case .failed:       return Color(red: 0.937, green: 0.267, blue: 0.267) // #EF4444
        case .stopped:      return Color(red: 0.580, green: 0.639, blue: 0.722) // #94A3B8
        }
    }

    /// Matching AppKit color for MenuBar status dot rendering.
    var nsColor: NSColor {
        switch self {
        case .preparing:    return NSColor(srgbRed: 0.376, green: 0.647, blue: 0.980, alpha: 1)
        case .memory:       return NSColor(srgbRed: 0.859, green: 0.153, blue: 0.467, alpha: 1)
        case .waiting:      return NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 1)
        case .thinking:     return NSColor(srgbRed: 0.965, green: 0.678, blue: 0.333, alpha: 1)
        case .tool:         return NSColor(srgbRed: 0.655, green: 0.545, blue: 0.980, alpha: 1)
        case .writing:      return NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 1)
        case .extras:       return NSColor(srgbRed: 0.545, green: 0.361, blue: 0.965, alpha: 1)
        case .reconnecting: return NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1)
        case .done:         return NSColor(srgbRed: 0.133, green: 0.773, blue: 0.369, alpha: 1)
        case .failed:       return NSColor(srgbRed: 0.937, green: 0.267, blue: 0.267, alpha: 1)
        case .stopped:      return NSColor(srgbRed: 0.580, green: 0.639, blue: 0.722, alpha: 1)
        }
    }

    var label: String {
        switch self {
        case .preparing:    return "준비중"
        case .memory:       return "메모리"
        case .waiting:      return "대기중"
        case .thinking:     return "추론중"
        case .tool:         return "도구 호출"
        case .writing:      return "응답 생성중"
        case .extras:       return "후처리"
        case .reconnecting: return "재접속중"
        case .done:         return "완료"
        case .failed:       return "실패"
        case .stopped:      return "중지됨"
        }
    }

    var sfSymbol: String {
        switch self {
        case .preparing:    return "doc.text.magnifyingglass"
        case .memory:       return "brain.head.profile"
        case .waiting:      return "ellipsis.bubble"
        case .thinking:     return "sparkles"
        case .tool:         return "wrench.and.screwdriver.fill"
        case .writing:      return "text.bubble.fill"
        case .extras:       return "wand.and.stars"
        case .reconnecting: return "arrow.triangle.2.circlepath"
        case .done:         return "checkmark.circle.fill"
        case .failed:       return "exclamationmark.triangle.fill"
        case .stopped:      return "stop.circle.fill"
        }
    }
}

/// Recent chat summary reported by Bridge v2.1 `pocketrisu:recent-chats`.
struct MacRecentChatItem: Identifiable, Codable, Equatable {
    var id: String { "\(chaId):\(chatId)" }
    let chaId: String
    let chatId: String
    let name: String
    let chatName: String
    let lastInteraction: Double
}

/// Snapshot of an active or recently finished generation job on macOS.
struct MacGenerationJob: Identifiable, Equatable {
    let id: String
    var title: String
    var model: String
    var liveModel: String
    var startedAt: Date
    var endedAt: Date?
    var avatarData: Data?
    var phase: MacGenerationPhase
    var chars: Int
    var thoughtChars: Int
    var thoughtPreview: String
    var preview: String
    var countUnit: String
    var speed: Int?
    var charsPerSec: Int?
    var toolName: String
    var retryInfo: String
    var recovering: Bool
    var firstTextAt: Date?
    var lastEvent: Date

    var displayTitle: String {
        title.isEmpty ? "PocketRisu" : title
    }

    var displayModel: String {
        if !liveModel.isEmpty { return liveModel }
        return model.isEmpty ? "PocketRisu" : model
    }

    var isTokenUnit: Bool {
        countUnit == "tokens"
    }

    var unitSuffix: String {
        isTokenUnit ? "t" : "자"
    }

    var speedSuffix: String {
        isTokenUnit ? "t/s" : "자/초"
    }

    var effectiveSpeed: Int? {
        if let speed, speed > 0 { return speed }
        if let charsPerSec, charsPerSec > 0 { return charsPerSec }
        return nil
    }

    var avatarNSImage: NSImage? {
        guard let avatarData else { return nil }
        return NSImage(data: avatarData)
    }

    func elapsedSeconds(at now: Date) -> Int {
        let end = endedAt ?? now
        return max(0, Int(end.timeIntervalSince(startedAt)))
    }

    func formattedElapsed(at now: Date) -> String {
        let sec = elapsedSeconds(at: now)
        let m = sec / 60
        let s = sec % 60
        return String(format: "%d:%02d", m, s)
    }
}

/// Tracks Bridge Protocol v2.1 generation events on macOS, driving:
/// - `MenuBarExtra` live indicator & popover
/// - App Nap prevention (`ProcessInfo.processInfo.beginActivity`)
/// - Dock tile badge (`NSApp.dockTile.badgeLabel`)
/// - Background `UNUserNotificationCenter` completion/failure alerts
@MainActor
final class MacGenerationTracker: ObservableObject {
    static let shared = MacGenerationTracker()

    @Published private(set) var activeJobs: [MacGenerationJob] = []
    @Published private(set) var recentFinishedJob: MacGenerationJob? = nil
    @Published private(set) var showFinishedMenuBarBadge: Bool = false
    @Published private(set) var recentChats: [MacRecentChatItem] = []
    @Published private(set) var tickDate: Date = Date()
    @Published private(set) var isAppNapPrevented: Bool = false
    @Published private(set) var lastEventTimestamp: Date? = nil

    var onStopRequested: ((String) -> Void)?
    var onRerollRequested: ((String) -> Void)?
    var onOpenChatRequested: ((String) -> Void)?
    var onOpenCharRequested: ((String, String) -> Void)?
    var onPollRequested: (() -> Void)?

    private var jobsByID: [String: MacGenerationJob] = [:]
    private var appNapActivity: NSObjectProtocol?
    private var tickTimer: Timer?
    private var recoveryTask: Task<Void, Never>?
    private var finishedDismissTask: Task<Void, Never>?
    private var badgeResetTask: Task<Void, Never>?
    private var unreadFinishedCount: Int = 0

    private let staleAfter: TimeInterval = 30 * 60
    private let recoveryGrace: TimeInterval = 25
    private let finishedPopoverDuration: TimeInterval = 2 * 60
    private let finishedMenuBarDuration: TimeInterval = 18

    private init() {}

    var isGenerating: Bool {
        !activeJobs.isEmpty
    }

    var primaryJob: MacGenerationJob? {
        if let active = activeJobs.first { return active }
        return recentFinishedJob
    }

    /// Compact label displayed directly in the macOS Menu Bar beside the status indicator.
    var menuBarCompactText: String? {
        if let active = activeJobs.first {
            switch active.phase {
            case .preparing:
                return "준비"
            case .memory:
                return "메모리"
            case .waiting:
                return "대기"
            case .thinking:
                if active.thoughtChars > 0 {
                    return "추론 \(Self.compactNumber(active.thoughtChars))\(active.unitSuffix)"
                }
                return "추론중"
            case .tool:
                return "도구"
            case .writing:
                if active.chars > 0 {
                    return "\(Self.compactNumber(active.chars))\(active.unitSuffix)"
                }
                return "생성중"
            case .extras:
                return "후처리"
            case .reconnecting:
                return active.retryInfo.isEmpty ? "재접속" : "재접속 \(active.retryInfo)"
            case .done:
                return "완료"
            case .failed:
                return "실패"
            case .stopped:
                return nil
            }
        }
        if showFinishedMenuBarBadge, let finished = recentFinishedJob {
            switch finished.phase {
            case .done: return "완료"
            case .failed: return "실패"
            default: return nil
            }
        }
        return nil
    }

    var menuBarPhase: MacGenerationPhase? {
        if let active = activeJobs.first { return active.phase }
        if showFinishedMenuBarBadge, let finished = recentFinishedJob { return finished.phase }
        return nil
    }

    // MARK: - Events from WebView Bridge

    func handle(_ body: [String: Any]) {
        guard let type = body["type"] as? String else { return }
        lastEventTimestamp = Date()

        if type == "recent-chats" {
            handleRecentChats(body["items"])
            return
        }

        guard let jobId = body["jobId"] as? String, !jobId.isEmpty else { return }
        switch type {
        case "start":
            start(
                jobId: jobId,
                title: body["title"] as? String ?? "",
                model: body["model"] as? String ?? "",
                stage: Self.intValue(body["stage"]) ?? 0,
                avatarBase64: body["avatar"] as? String
            )
        case "progress":
            progress(
                jobId: jobId,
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
                retryInfo: body["retryInfo"] as? String
            )
        case "end":
            let phase: MacGenerationPhase
            switch body["status"] as? String {
            case "done": phase = .done
            case "stopped": phase = .stopped
            default: phase = .failed
            }
            finish(
                jobId: jobId,
                phase: phase,
                chars: Self.intValue(body["chars"]),
                preview: body["preview"] as? String,
                thoughtChars: Self.intValue(body["thoughtChars"]),
                countUnit: body["countUnit"] as? String
            )
        default:
            break
        }
    }

    func pageWasLost(allowRecovery: Bool = true) {
        if !allowRecovery || jobsByID.isEmpty {
            recoveryTask?.cancel()
            recoveryTask = nil
            jobsByID.removeAll()
            rebuildPublishedState()
            return
        }
        let now = Date()
        for key in Array(jobsByID.keys) {
            guard var job = jobsByID[key] else { continue }
            job.recovering = true
            job.phase = .reconnecting
            job.lastEvent = now
            jobsByID[key] = job
        }
        rebuildPublishedState()
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.recoveryGrace ?? 25) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            for (jobId, job) in self.jobsByID where job.recovering {
                self.jobsByID.removeValue(forKey: jobId)
            }
            self.rebuildPublishedState()
        }
    }

    func appDidBecomeActive() {
        unreadFinishedCount = 0
        showFinishedMenuBarBadge = false
        badgeResetTask?.cancel()
        badgeResetTask = nil
        updateDockBadge()
    }

    func dismissRecentFinished() {
        finishedDismissTask?.cancel()
        finishedDismissTask = nil
        badgeResetTask?.cancel()
        badgeResetTask = nil
        recentFinishedJob = nil
        showFinishedMenuBarBadge = false
    }

    // MARK: - Actions

    func requestStop(jobId: String) {
        guard !jobId.isEmpty else { return }
        onStopRequested?(jobId)
    }

    func requestReroll(jobId: String) {
        guard !jobId.isEmpty else { return }
        onRerollRequested?(jobId)
    }

    func openChat(jobId: String) {
        guard !jobId.isEmpty else { return }
        onOpenChatRequested?(jobId)
    }

    func openChar(chaId: String, chatId: String) {
        guard !chaId.isEmpty else { return }
        onOpenCharRequested?(chaId, chatId)
    }

    // MARK: - App Nap & Shutdown

    func syncAppNapAssertion() {
        let shouldPrevent = !jobsByID.isEmpty && MacServerStore.shared.preventAppNap
        if shouldPrevent {
            if appNapActivity == nil {
                appNapActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                    reason: "PocketRisu AI generation"
                )
                isAppNapPrevented = true
            }
        } else if let activity = appNapActivity {
            ProcessInfo.processInfo.endActivity(activity)
            appNapActivity = nil
            isAppNapPrevented = false
        }
    }

    func shutdown() {
        tickTimer?.invalidate()
        tickTimer = nil
        recoveryTask?.cancel()
        finishedDismissTask?.cancel()
        badgeResetTask?.cancel()
        if let activity = appNapActivity {
            ProcessInfo.processInfo.endActivity(activity)
            appNapActivity = nil
            isAppNapPrevented = false
        }
        NSApp?.dockTile.badgeLabel = nil
    }

    // MARK: - Lifecycle Internals

    private func start(jobId: String, title: String, model: String, stage: Int, avatarBase64: String?) {
        let now = Date()
        if var existing = jobsByID[jobId] {
            guard existing.recovering else { return }
            existing.recovering = false
            existing.phase = Self.phaseFor(explicitPhase: nil, stage: stage, chars: existing.chars, thinking: false, extras: false)
            existing.retryInfo = ""
            existing.lastEvent = now
            jobsByID[jobId] = existing
            if !jobsByID.values.contains(where: \.recovering) {
                recoveryTask?.cancel()
                recoveryTask = nil
            }
            rebuildPublishedState()
            return
        }

        let initialPhase = Self.phaseFor(explicitPhase: nil, stage: stage, chars: 0, thinking: false, extras: false)
        let job = MacGenerationJob(
            id: jobId,
            title: String(title.prefix(48)),
            model: model.isEmpty ? "PocketRisu" : String(model.prefix(48)),
            liveModel: "",
            startedAt: now,
            endedAt: nil,
            avatarData: Self.decodeAvatar(avatarBase64),
            phase: initialPhase,
            chars: 0,
            thoughtChars: 0,
            thoughtPreview: "",
            preview: "",
            countUnit: "chars",
            speed: nil,
            charsPerSec: nil,
            toolName: "",
            retryInfo: "",
            recovering: false,
            firstTextAt: nil,
            lastEvent: now
        )
        jobsByID[jobId] = job
        showFinishedMenuBarBadge = false
        rebuildPublishedState()
    }

    private func progress(
        jobId: String,
        chars: Int,
        preview: String,
        thinking: Bool,
        extras: Bool,
        stage: Int,
        explicitPhase: String?,
        liveModel: String?,
        thoughtChars: Int?,
        thoughtPreview: String?,
        countUnit: String?,
        speed: Int?,
        toolName: String?,
        retryInfo: String?
    ) {
        guard var job = jobsByID[jobId] else { return }
        let now = Date()
        let wasRecovering = job.recovering
        job.recovering = false
        job.lastEvent = now

        let safeChars = max(0, chars)
        if safeChars > 0 && job.firstTextAt == nil { job.firstTextAt = now }
        job.chars = safeChars
        job.preview = Self.clip(preview)

        if let thoughtChars, thoughtChars >= 0 {
            job.thoughtChars = max(job.thoughtChars, thoughtChars)
        }
        if let thoughtPreview, !thoughtPreview.isEmpty {
            job.thoughtPreview = Self.flatten(String(thoughtPreview.prefix(140)))
        }
        if let countUnit, (countUnit == "tokens" || countUnit == "chars") {
            job.countUnit = countUnit
        }
        if let liveModel, !liveModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            job.liveModel = String(liveModel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        }
        if let speed, speed > 0 {
            job.speed = speed
        } else if speed == 0 {
            job.speed = nil
        }

        let phase = Self.phaseFor(
            explicitPhase: explicitPhase,
            stage: stage,
            chars: safeChars,
            thinking: thinking,
            extras: extras
        )
        job.phase = phase

        if phase == .tool {
            job.toolName = String((toolName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        } else {
            job.toolName = ""
        }

        if phase == .reconnecting {
            job.retryInfo = String((retryInfo ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        } else {
            job.retryInfo = ""
        }

        if phase == .writing, let first = job.firstTextAt {
            let elapsed = now.timeIntervalSince(first)
            if elapsed >= 1.5 {
                let cps = Int(Double(safeChars) / elapsed)
                job.charsPerSec = cps > 0 ? cps : nil
            }
        } else {
            job.charsPerSec = nil
        }

        jobsByID[jobId] = job
        if wasRecovering && !jobsByID.values.contains(where: \.recovering) {
            recoveryTask?.cancel()
            recoveryTask = nil
        }
        rebuildPublishedState()
    }

    private func finish(
        jobId: String,
        phase: MacGenerationPhase,
        chars: Int?,
        preview: String?,
        thoughtChars: Int?,
        countUnit: String?
    ) {
        guard var job = jobsByID.removeValue(forKey: jobId) else { return }
        job.phase = phase
        if let chars { job.chars = max(0, chars) }
        if let preview { job.preview = Self.clip(preview) }
        if let thoughtChars, thoughtChars >= 0 {
            job.thoughtChars = max(job.thoughtChars, thoughtChars)
        }
        if let countUnit, (countUnit == "tokens" || countUnit == "chars") {
            job.countUnit = countUnit
        }
        job.toolName = ""
        job.retryInfo = ""
        job.endedAt = Date()

        let appActive = NSApp?.isActive ?? false
        if phase == .done || phase == .failed {
            recentFinishedJob = job
            showFinishedMenuBarBadge = true
            scheduleFinishedCleanup()
            if !appActive {
                unreadFinishedCount += 1
                notify(job: job)
            }
        } else {
            if recentFinishedJob?.id == jobId {
                recentFinishedJob = nil
            }
        }

        rebuildPublishedState()
    }

    private func scheduleFinishedCleanup() {
        finishedDismissTask?.cancel()
        finishedDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.finishedPopoverDuration ?? 120) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.recentFinishedJob = nil
        }

        badgeResetTask?.cancel()
        badgeResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.finishedMenuBarDuration ?? 18) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.showFinishedMenuBarBadge = false
        }
    }

    private func rebuildPublishedState() {
        activeJobs = jobsByID.values.sorted { $0.startedAt > $1.startedAt }
        syncAppNapAssertion()
        updateDockBadge()
        if activeJobs.isEmpty {
            tickTimer?.invalidate()
            tickTimer = nil
        } else {
            startTickTimerIfNeeded()
        }
    }

    private func startTickTimerIfNeeded() {
        guard tickTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Date()
                self.tickDate = now
                var removedAny = false
                for (jobId, job) in self.jobsByID where now.timeIntervalSince(job.lastEvent) > self.staleAfter {
                    self.jobsByID.removeValue(forKey: jobId)
                    removedAny = true
                }
                if removedAny {
                    self.rebuildPublishedState()
                }
                if !self.jobsByID.isEmpty {
                    self.onPollRequested?()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func updateDockBadge() {
        guard let dockTile = NSApp?.dockTile else { return }
        if !activeJobs.isEmpty {
            dockTile.badgeLabel = "●"
        } else if unreadFinishedCount > 0 {
            dockTile.badgeLabel = "\(unreadFinishedCount)"
        } else {
            dockTile.badgeLabel = nil
        }
    }

    private func notify(job: MacGenerationJob) {
        let statusLabel: String
        switch job.phase {
        case .done: statusLabel = "응답 완료"
        case .failed: statusLabel = "생성 실패"
        default: return
        }

        let content = UNMutableNotificationContent()
        content.title = job.title.isEmpty ? statusLabel : "\(job.title) · \(statusLabel)"
        var subParts: [String] = []
        if !job.displayModel.isEmpty { subParts.append(job.displayModel) }
        if job.chars > 0 { subParts.append("\(job.chars.formatted())\(job.unitSuffix)") }
        content.subtitle = subParts.joined(separator: " · ")
        let tail = Self.flatten(job.preview)
        content.body = tail.isEmpty ? "클릭해서 PocketRisu에서 확인하세요." : String(tail.suffix(160))
        content.sound = .default
        content.userInfo = ["jobId": job.id]

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func handleRecentChats(_ raw: Any?) {
        guard let list = raw as? [[String: Any]] else { return }
        var parsed: [MacRecentChatItem] = []
        for item in list.prefix(12) {
            guard let chaId = item["chaId"] as? String, !chaId.isEmpty else { continue }
            let chatId = item["chatId"] as? String ?? ""
            let name = item["name"] as? String ?? ""
            let chatName = item["chatName"] as? String ?? ""
            let ts = (item["lastInteraction"] as? Double)
                ?? (item["lastInteraction"] as? NSNumber)?.doubleValue
                ?? 0
            parsed.append(MacRecentChatItem(chaId: chaId, chatId: chatId, name: name, chatName: chatName, lastInteraction: ts))
        }
        recentChats = parsed
    }

    // MARK: - Helpers

    private static func phaseFor(
        explicitPhase: String?,
        stage: Int,
        chars: Int,
        thinking: Bool,
        extras: Bool
    ) -> MacGenerationPhase {
        if let raw = explicitPhase?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty,
           let parsed = MacGenerationPhase(rawValue: raw),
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

    private static func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let d = raw as? Double, d.isFinite { return Int(d.rounded()) }
        if let n = raw as? NSNumber { return n.intValue }
        return nil
    }

    private static func decodeAvatar(_ raw: String?) -> Data? {
        guard let raw, !raw.isEmpty else { return nil }
        let cleaned: String
        if let comma = raw.firstIndex(of: ","), raw[..<comma].lowercased().hasPrefix("data:") {
            cleaned = String(raw[raw.index(after: comma)...])
        } else {
            cleaned = raw
        }
        guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
              !data.isEmpty,
              data.count <= 65_536,
              NSImage(data: data) != nil else {
            return nil
        }
        return data
    }

    private static func clip(_ s: String) -> String {
        String(s.suffix(220))
    }

    private static func flatten(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s*\\n\\s*", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func compactNumber(_ n: Int) -> String {
        if n >= 10_000 {
            return String(format: "%.1fk", Double(n) / 1000.0)
        }
        return "\(n)"
    }
}
