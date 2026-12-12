import AppKit
import SwiftUI
import UserNotifications

/// Coordinates showing, activating, or toggling the primary PocketRisu macOS window
/// from `MenuBarExtra`, Carbon global hotkey (`⌥Space`), Dock icon clicks, and notifications.
@MainActor
final class MacWindowCoordinator {
    static let shared = MacWindowCoordinator()

    var openMainWindowAction: (() -> Void)?

    private init() {}

    func findMainWindow() -> NSWindow? {
        NSApp.windows.first { window in
            window.canBecomeMain
                && !(window is NSPanel)
                && !window.title.contains("로그인 / 인증")
        }
    }

    func showMainWindow() {
        if let window = findMainWindow() {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        } else {
            openMainWindowAction?()
            NSApp.activate()
        }
    }

    func toggleMainWindow() {
        if NSApp.isActive,
           let window = findMainWindow(),
           window.isVisible,
           !window.isMiniaturized,
           window.isKeyWindow {
            NSApp.hide(nil)
        } else {
            showMainWindow()
        }
    }
}

@main
struct PocketRisuMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @StateObject private var serverStore = MacServerStore.shared
    @StateObject private var tracker = MacGenerationTracker.shared
    @StateObject private var appLock = MacAppLockManager.shared
    @State private var reloadTrigger = 0
    @State private var showSettings = false
    @State private var showQuickUtility = false

    var body: some Scene {
        WindowGroup("PocketRisu", id: "main") {
            MacRootView(
                serverStore: serverStore,
                tracker: tracker,
                appLock: appLock,
                reloadTrigger: $reloadTrigger,
                showSettings: $showSettings,
                showQuickUtility: $showQuickUtility
            )
            .frame(minWidth: 780, minHeight: 540)
        }
        .defaultSize(width: 1220, height: 840)
        .handlesExternalEvents(matching: Set(["*"]))
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("설정…") {
                    MacWindowCoordinator.shared.showMainWindow()
                    showSettings = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandMenu("PocketRisu") {
                Button("페이지 새로고침") {
                    reloadTrigger += 1
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("빠른 도구 패널…") {
                    MacWindowCoordinator.shared.showMainWindow()
                    showQuickUtility = true
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("서버 프로필 1") {
                    serverStore.selectProfile(atIndex: 0)
                }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(serverStore.profiles.count < 1)

                Button("서버 프로필 2") {
                    serverStore.selectProfile(atIndex: 1)
                }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(serverStore.profiles.count < 2)

                Button("서버 프로필 3") {
                    serverStore.selectProfile(atIndex: 2)
                }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(serverStore.profiles.count < 3)

                Divider()

                Button("지금 잠금") {
                    appLock.lockNow()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!serverStore.appLockEnabled)
            }
        }

        // macOS Menu Bar Live Indicator (macOS counterpart to Dynamic Island)
        MenuBarExtra {
            MenuBarPopoverView(
                serverStore: serverStore,
                tracker: tracker,
                onReload: {
                    reloadTrigger += 1
                },
                onOpenQuickUtility: {
                    MacWindowCoordinator.shared.showMainWindow()
                    showQuickUtility = true
                },
                onOpenSettings: {
                    MacWindowCoordinator.shared.showMainWindow()
                    showSettings = true
                }
            )
        } label: {
            MenuBarLabelView(tracker: tracker)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Main Window Root View

struct MacRootView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var serverStore: MacServerStore
    @ObservedObject var tracker: MacGenerationTracker
    @ObservedObject var appLock: MacAppLockManager
    @Binding var reloadTrigger: Int
    @Binding var showSettings: Bool
    @Binding var showQuickUtility: Bool

    @State private var loadError: String? = nil
    @State private var isLoading: Bool = false
    @State private var availableUpdate: MacUpdateChecker.Release? = nil

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let activeURL = serverStore.activeURL, let activeProfile = serverStore.activeProfile {
                MacWebView(
                    url: activeURL,
                    reloadToken: reloadTrigger,
                    loadError: $loadError,
                    isLoading: $isLoading
                )
                .id(activeProfile.id.uuidString + "|" + activeURL.absoluteString)

                if isLoading && loadError == nil {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("\(activeProfile.name) 연결 중…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
                }

                if let loadError {
                    MacErrorOverlay(
                        serverName: activeProfile.name,
                        message: loadError,
                        onRetry: {
                            self.loadError = nil
                            reloadTrigger += 1
                        },
                        onOpenSettings: {
                            showSettings = true
                        }
                    )
                }
            } else {
                MacSettingsView(
                    isInitialSetup: true,
                    serverStore: serverStore,
                    onReload: {
                        loadError = nil
                        reloadTrigger += 1
                    }
                )
            }

            if appLock.isLocked {
                MacAppLockOverlay(manager: appLock)
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            MacWindowCoordinator.shared.openMainWindowAction = {
                openWindow(id: "main")
            }
            MacHotKeyManager.shared.onTrigger = {
                MacWindowCoordinator.shared.toggleMainWindow()
            }
            MacHotKeyManager.shared.setEnabled(serverStore.globalHotkeyEnabled)
        }
        .sheet(isPresented: $showSettings) {
            MacSettingsView(
                isInitialSetup: false,
                serverStore: serverStore,
                onReload: {
                    loadError = nil
                    reloadTrigger += 1
                },
                onClose: {
                    showSettings = false
                }
            )
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showQuickUtility) {
            MacQuickUtilitySheet(
                serverStore: serverStore,
                tracker: tracker,
                onReload: {
                    loadError = nil
                    reloadTrigger += 1
                },
                onOpenSettings: {
                    showSettings = true
                },
                onClose: {
                    showQuickUtility = false
                }
            )
            .preferredColorScheme(.dark)
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .onChange(of: appLock.isLocked) { _, locked in
            if locked {
                showSettings = false
                showQuickUtility = false
            }
        }
        .onChange(of: serverStore.activeProfileID) { _, _ in
            loadError = nil
        }
        .task(id: serverStore.activeURL != nil) {
            guard serverStore.activeURL != nil else { return }
            availableUpdate = await MacUpdateChecker.checkAutomatically(force: true)
        }
        .alert(
            "새 업데이트 있음 (\(availableUpdate?.tag ?? ""))",
            isPresented: Binding(
                get: { availableUpdate != nil },
                set: { if !$0 { availableUpdate = nil } }
            ),
            presenting: availableUpdate
        ) { release in
            if let dmgURL = release.dmgURL {
                Button("DMG 다운로드") { MacUpdateChecker.open(dmgURL) }
            }
            Button("릴리즈 페이지 보기") { MacUpdateChecker.open(release.htmlURL) }
            Button("이 버전 건너뛰기") { MacUpdateChecker.skip(tag: release.tag) }
            Button("나중에", role: .cancel) {}
        } message: { release in
            let header = "현재 버전: v\(MacUpdateChecker.currentVersion) → 최신 버전: \(release.tag)"
            let body = release.notes.isEmpty ? "" : "\n\n" + String(release.notes.prefix(320)) + (release.notes.count > 320 ? "…" : "")
            Text(header + body)
        }
    }

    private func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "pocketrisu" else { return }
        let host = url.host?.lowercased() ?? ""
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query: (String) -> String = { name in
            comps?.queryItems?.first(where: { $0.name == name })?.value ?? ""
        }

        switch host {
        case "settings":
            MacWindowCoordinator.shared.showMainWindow()
            showSettings = true
        case "open":
            let jobId = query("jobId")
            MacWindowCoordinator.shared.showMainWindow()
            if !jobId.isEmpty { tracker.openChat(jobId: jobId) }
        case "open-char":
            let chaId = query("chaId")
            let chatId = query("chatId")
            MacWindowCoordinator.shared.showMainWindow()
            if !chaId.isEmpty { tracker.openChar(chaId: chaId, chatId: chatId) }
        case "stop":
            let jobId = query("jobId")
            if !jobId.isEmpty { tracker.requestStop(jobId: jobId) }
        case "reroll":
            let jobId = query("jobId")
            if !jobId.isEmpty { tracker.requestReroll(jobId: jobId) }
        default:
            MacWindowCoordinator.shared.showMainWindow()
        }
    }
}

private struct MacErrorOverlay: View {
    let serverName: String
    let message: String
    let onRetry: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.75).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(MacGenerationPhase.failed.color)
                Text("\(serverName) 연결 실패")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("다시 시도", action: onRetry)
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.204, green: 0.827, blue: 0.600))
                    Button("서버 설정", action: onOpenSettings)
                        .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
            .padding(28)
            .frame(maxWidth: 420)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
        }
    }
}

// MARK: - MenuBarExtra Live Indicator Label

struct MenuBarLabelView: View {
    @ObservedObject var tracker: MacGenerationTracker

    var body: some View {
        if let text = tracker.menuBarCompactText, let phase = tracker.menuBarPhase {
            HStack(spacing: 5) {
                Image(nsImage: Self.statusDotImage(color: phase.nsColor))
                Text(text)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
            }
        } else {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
        }
    }

    private static func statusDotImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 10, height: 10)
        let image = NSImage(size: size, flipped: false) { rect in
            color.withAlphaComponent(0.28).setFill()
            NSBezierPath(ovalIn: rect).fill()
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

// MARK: - MenuBarExtra Rich Popover (Dynamic Island Counterpart)

struct MenuBarPopoverView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var serverStore: MacServerStore
    @ObservedObject var tracker: MacGenerationTracker
    let onReload: () -> Void
    let onOpenQuickUtility: () -> Void
    let onOpenSettings: () -> Void

    private let accentEmerald = Color(red: 0.204, green: 0.827, blue: 0.600)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Popover Header
            HStack(spacing: 8) {
                Image(systemName: "bubble.left.and.text.bubble.right.fill")
                    .foregroundStyle(accentEmerald)
                Text("PocketRisu")
                    .font(.headline)
                Spacer()
                if tracker.isAppNapPrevented {
                    Label("활성 유지", systemImage: "bolt.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(MacGenerationPhase.thinking.color)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(MacGenerationPhase.thinking.color.opacity(0.16), in: Capsule())
                } else if let active = serverStore.activeProfile {
                    Text(active.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // Live Generation / Completion Card
            if let job = tracker.primaryJob {
                liveGenerationCard(job: job)
            } else {
                idleStatusCard
            }

            // Multi-server profile quick switcher
            if !serverStore.profiles.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("서버 프로필")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(serverStore.profiles.enumerated()), id: \.element.id) { idx, profile in
                        let isActive = serverStore.activeProfile?.id == profile.id
                        Button {
                            serverStore.selectProfile(id: profile.id)
                            MacWindowCoordinator.shared.showMainWindow()
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(isActive ? accentEmerald : Color.secondary.opacity(0.35))
                                    .frame(width: 6, height: 6)
                                Text(profile.name)
                                    .font(.subheadline.weight(isActive ? .semibold : .regular))
                                    .lineLimit(1)
                                Spacer()
                                if idx < 3 {
                                    Text("⌘\(idx + 1)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(isActive ? accentEmerald.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            // Quick desktop controls
            VStack(spacing: 3) {
                popoverMenuButton(title: "창 토글", shortcut: "⌥Space", icon: "macwindow") {
                    MacWindowCoordinator.shared.openMainWindowAction = { openWindow(id: "main") }
                    MacWindowCoordinator.shared.toggleMainWindow()
                }
                popoverMenuButton(title: "새로고침", shortcut: "⌘R", icon: "arrow.clockwise") {
                    onReload()
                }
                popoverMenuButton(title: "빠른 도구 패널", shortcut: "⌘K", icon: "command") {
                    MacWindowCoordinator.shared.openMainWindowAction = { openWindow(id: "main") }
                    onOpenQuickUtility()
                }
                popoverMenuButton(title: "설정…", shortcut: "⌘,", icon: "gearshape") {
                    MacWindowCoordinator.shared.openMainWindowAction = { openWindow(id: "main") }
                    onOpenSettings()
                }

                Divider().padding(.vertical, 2)

                popoverMenuButton(title: "PocketRisu 종료", shortcut: "⌘Q", icon: "power", isDestructive: true) {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 344)
        .preferredColorScheme(.dark)
        .onAppear {
            MacWindowCoordinator.shared.openMainWindowAction = { openWindow(id: "main") }
        }
    }

    private var idleStatusCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.title3)
                .foregroundStyle(accentEmerald.opacity(0.85))
                .frame(width: 34, height: 34)
                .background(accentEmerald.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("진행 중인 생성 없음")
                    .font(.subheadline.weight(.medium))
                Text(serverStore.activeProfile != nil
                     ? "응답이 시작되면 실시간 진행 상황이 표시됩니다."
                     : "설정에서 PocketRisu 서버를 등록하세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func liveGenerationCard(job: MacGenerationJob) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Avatar + character title + routed model + phase badge
            HStack(spacing: 10) {
                avatarView(job: job)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(job.displayTitle)
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                        Spacer()
                        HStack(spacing: 4) {
                            Image(systemName: job.phase.sfSymbol)
                                .font(.caption2)
                            Text(job.phase.label)
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(job.phase.color)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(job.phase.color.opacity(0.16), in: Capsule())
                    }

                    Text(job.displayModel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // 4-Stage Pipeline Progress Bar
            PipelineStageBar(phase: job.phase)

            // Tool name or retry info badge
            if job.phase == .tool && !job.toolName.isEmpty {
                Label("도구: \(job.toolName)", systemImage: "wrench.and.screwdriver.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MacGenerationPhase.tool.color)
                    .lineLimit(1)
            } else if job.phase == .reconnecting && !job.retryInfo.isEmpty {
                Label("재시도 중 (\(job.retryInfo))", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MacGenerationPhase.reconnecting.color)
                    .lineLimit(1)
            }

            // Live 1-line thoughtPreview or answer preview
            if let previewLine = previewText(for: job) {
                Text(previewLine)
                    .font(.caption)
                    .foregroundStyle(job.phase == .thinking ? MacGenerationPhase.thinking.color.opacity(0.92) : .primary.opacity(0.88))
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }

            // Metrics row: elapsed time + counts + speed
            HStack(spacing: 10) {
                Label(job.formattedElapsed(at: tracker.tickDate), systemImage: "clock")
                if job.thoughtChars > 0 {
                    Text("추론 \(job.thoughtChars.formatted())\(job.unitSuffix)")
                        .foregroundStyle(MacGenerationPhase.thinking.color)
                }
                if job.chars > 0 {
                    Text("출력 \(job.chars.formatted())\(job.unitSuffix)")
                        .foregroundStyle(MacGenerationPhase.writing.color)
                }
                Spacer()
                if let speed = job.effectiveSpeed {
                    Text("\(speed)\(job.speedSuffix)")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            // Interactive action buttons: 중지 / 리롤 / 창 열기
            HStack(spacing: 8) {
                if job.phase.isActive {
                    Button {
                        tracker.requestStop(jobId: job.id)
                    } label: {
                        Label("중지", systemImage: "stop.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MacGenerationPhase.failed.color)
                    .controlSize(.small)
                } else {
                    Button {
                        tracker.requestReroll(jobId: job.id)
                    } label: {
                        Label("리롤", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accentEmerald)
                    .controlSize(.small)
                }

                Button {
                    MacWindowCoordinator.shared.openMainWindowAction = { openWindow(id: "main") }
                    MacWindowCoordinator.shared.showMainWindow()
                    tracker.openChat(jobId: job.id)
                } label: {
                    Label("창 열기", systemImage: "macwindow")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if job.phase.isTerminal {
                    Button {
                        tracker.dismissRecentFinished()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("완료 카드 닫기")
                }
            }
        }
        .padding(12)
        .background(job.phase.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(job.phase.color.opacity(0.32), lineWidth: 1)
        )
    }

    private func avatarView(job: MacGenerationJob) -> some View {
        ZStack {
            if let nsImage = job.avatarNSImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(job.phase.color.opacity(0.18))
                    .frame(width: 40, height: 40)
                    .overlay(
                        Image(systemName: job.phase.sfSymbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(job.phase.color)
                    )
            }
        }
        .overlay(
            Circle()
                .stroke(job.phase.color, lineWidth: 2.2)
        )
    }

    private func previewText(for job: MacGenerationJob) -> String? {
        if job.phase == .thinking {
            if serverStore.showThoughtPreview, !job.thoughtPreview.isEmpty {
                return "💭 \(job.thoughtPreview)"
            }
            return nil
        }
        let cleaned = job.preview
            .replacingOccurrences(of: "\\s*\\n\\s*", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private func popoverMenuButton(
        title: String,
        shortcut: String,
        icon: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .frame(width: 16)
                    .foregroundStyle(isDestructive ? MacGenerationPhase.failed.color : .secondary)
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(isDestructive ? MacGenerationPhase.failed.color : .primary)
                Spacer()
                Text(shortcut)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 4-stage pipeline progress bar:
/// 🔵 준비 (#60A5FA) → 🔴 메모리 (#DB2777) → 🟠추론/🟣도구/🟢생성 → 🟣 후처리 (#8B5CF6)
private struct PipelineStageBar: View {
    let phase: MacGenerationPhase

    private var stage3Color: Color {
        switch phase {
        case .thinking: return MacGenerationPhase.thinking.color
        case .tool: return MacGenerationPhase.tool.color
        case .reconnecting: return MacGenerationPhase.reconnecting.color
        default: return MacGenerationPhase.writing.color
        }
    }

    private var stage3Label: String {
        switch phase {
        case .thinking: return "추론"
        case .tool: return "도구"
        case .reconnecting: return "재접속"
        default: return "생성"
        }
    }

    var body: some View {
        let current = phase.pipelineStage
        let segments: [(idx: Int, label: String, color: Color)] = [
            (1, "준비", MacGenerationPhase.preparing.color),
            (2, "메모리", MacGenerationPhase.memory.color),
            (3, stage3Label, stage3Color),
            (4, "후처리", MacGenerationPhase.extras.color),
        ]

        VStack(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(segments, id: \.idx) { seg in
                    let isReached = phase == .done || (current >= seg.idx && current > 0)
                    let isCurrent = phase.isActive && current == seg.idx
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(isReached ? seg.color.opacity(isCurrent ? 1.0 : 0.72) : Color.white.opacity(0.12))
                        .frame(height: isCurrent ? 6 : 4)
                }
            }

            HStack {
                ForEach(segments, id: \.idx) { seg in
                    let isCurrent = phase.isActive && current == seg.idx
                    Text(seg.label)
                        .font(.system(size: 9, weight: isCurrent ? .bold : .regular))
                        .foregroundStyle(isCurrent ? seg.color : .secondary)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

// MARK: - AppKit App Delegate

final class MacAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }

        MainActor.assumeIsolated {
            MacHotKeyManager.shared.onTrigger = {
                MacWindowCoordinator.shared.toggleMainWindow()
            }
            MacHotKeyManager.shared.setEnabled(MacServerStore.shared.globalHotkeyEnabled)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated {
            MacGenerationTracker.shared.appDidBecomeActive()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep PocketRisu alive in the Menu Bar with live progress & Option+Space summon.
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            MainActor.assumeIsolated {
                MacWindowCoordinator.shared.showMainWindow()
            }
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            MacHotKeyManager.shared.unregister()
            MacGenerationTracker.shared.shutdown()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        DispatchQueue.main.async {
            let isActive = NSApp?.isActive ?? false
            completionHandler(isActive ? [] : [.banner, .sound])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let jobId = response.notification.request.content.userInfo["jobId"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                MacWindowCoordinator.shared.showMainWindow()
                if let jobId, !jobId.isEmpty {
                    MacGenerationTracker.shared.openChat(jobId: jobId)
                }
            }
            completionHandler()
        }
    }
}
