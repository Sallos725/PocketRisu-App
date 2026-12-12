import Darwin
import SwiftUI
import UIKit
import WebKit

/// Sleek Liquid Glass bottom sheet invoked via a non-blocking 3-finger tap on the WebView.
/// Displays live runtime diagnostics, instant toggles (without reloading the WebView),
/// and quick maintenance actions.
struct QuickUtilityOverlay: View {
    let serverURL: URL?
    let onReload: () -> Void
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    @State private var audioKeepAlive: Bool = KeepAlive.isAudioKeepAliveEnabled
    @State private var showThoughtPreview: Bool = GenerationTracker.isShowThoughtPreviewEnabled
    @State private var hapticsEnabled: Bool = AppLockSettings.isHapticsEnabled
    @State private var appLockEnabled: Bool = AppLockSettings.isLockEnabled

    @State private var activeCount: Int = 0
    @State private var activePhase: String = "대기 중"
    @State private var memoryMB: Double = 0
    @State private var statusBanner: String?
    @State private var clearingCache = false

    private let accentEmerald = Color(red: 0.204, green: 0.827, blue: 0.600)

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                headerRow
                diagnosticsCard
                quickTogglesCard
                quickActionsCard
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 26)
            .frame(maxWidth: .infinity)
        }
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.07, blue: 0.10),
                    Color(red: 0.02, green: 0.03, blue: 0.05),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .onAppear {
            refreshDiagnostics()
        }
        .task {
            while !Task.isCancelled {
                refreshDiagnostics()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("빠른 도구")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                Text("3손가락 탭으로 언제든 열 수 있습니다")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.68))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("닫기")
        }
    }

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("실시간 진단", systemImage: "waveform.path.ecg")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.92))

            HStack(spacing: 8) {
                DiagnosticTile(
                    icon: "globe",
                    label: "서버",
                    value: serverHostDisplay,
                    tint: serverURL != nil ? accentEmerald : .secondary
                )
                DiagnosticTile(
                    icon: activeCount > 0 ? "sparkles" : "moon.zzz",
                    label: "생성 상태",
                    value: activeCount > 0 ? "\(activePhase) (\(activeCount))" : "대기 중",
                    tint: activeCount > 0 ? accentEmerald : .secondary
                )
                DiagnosticTile(
                    icon: "memorychip",
                    label: "메모리",
                    value: String(format: "%.1f MB", memoryMB),
                    tint: memoryMB >= 350 ? Color(red: 0.965, green: 0.678, blue: 0.333) : Color(red: 0.376, green: 0.647, blue: 0.980)
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassSurface(cornerRadius: 22)
    }

    private var quickTogglesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("빠른 설정", systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.92))

            Toggle(isOn: Binding(
                get: { audioKeepAlive },
                set: { newValue in
                    audioKeepAlive = newValue
                    UserDefaults.standard.set(newValue, forKey: "audio_keepalive")
                    KeepAlive.shared.refreshAudioPreference()
                    triggerSelectionHaptic()
                }
            )) {
                Label("백그라운드 유지 (음악 공존)", systemImage: "music.note")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }
            .tint(accentEmerald)

            Divider().overlay(Color.white.opacity(0.10))

            Toggle(isOn: Binding(
                get: { showThoughtPreview },
                set: { newValue in
                    showThoughtPreview = newValue
                    UserDefaults.standard.set(newValue, forKey: "show_thought_preview")
                    GenerationTracker.shared.refreshLiveActivityPreferences()
                    triggerSelectionHaptic()
                }
            )) {
                Label("추론 1줄 미리보기", systemImage: "brain")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }
            .tint(accentEmerald)

            Divider().overlay(Color.white.opacity(0.10))

            Toggle(isOn: Binding(
                get: { hapticsEnabled },
                set: { newValue in
                    hapticsEnabled = newValue
                    AppLockSettings.isHapticsEnabled = newValue
                    if newValue { triggerSelectionHaptic() }
                }
            )) {
                Label("햅틱 피드백", systemImage: "iphone.radiowaves.left.and.right")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }
            .tint(accentEmerald)

            Divider().overlay(Color.white.opacity(0.10))

            Toggle(isOn: Binding(
                get: { appLockEnabled },
                set: { newValue in
                    appLockEnabled = newValue
                    AppLockSettings.isLockEnabled = newValue
                    triggerSelectionHaptic()
                }
            )) {
                Label("앱 잠금", systemImage: "lock.shield")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }
            .tint(accentEmerald)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassSurface(cornerRadius: 22)
    }

    private var quickActionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("빠른 작업", systemImage: "bolt.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.92))

            HStack(spacing: 10) {
                Button {
                    triggerSelectionHaptic()
                    onReload()
                } label: {
                    Label("새로고침", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .liquidGlassButton()

                Button {
                    clearWebCache()
                } label: {
                    Label(clearingCache ? "정리 중…" : "웹 캐시 정리", systemImage: "trash")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .disabled(clearingCache)
                .liquidGlassButton()
            }

            if let statusBanner {
                Label(statusBanner, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(accentEmerald)
            }

            Button {
                triggerSelectionHaptic()
                onOpenSettings()
            } label: {
                Label("전체 설정 열기", systemImage: "gearshape.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
            }
            .liquidGlassProminentButton()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassSurface(cornerRadius: 22)
    }

    private var serverHostDisplay: String {
        guard let url = serverURL, let host = url.host, !host.isEmpty else { return "미설정" }
        let scheme = (url.scheme ?? "").lowercased()
        let isDefaultPort = (scheme == "https" && url.port == 443) || (scheme == "http" && url.port == 80)
        if let port = url.port, !isDefaultPort {
            return "\(host):\(port)"
        }
        return host
    }

    private func refreshDiagnostics() {
        activeCount = GenerationTracker.shared.activeCount
        activePhase = GenerationTracker.shared.activePhaseSummary
        memoryMB = Self.memoryFootprintMB()
    }

    private func clearWebCache() {
        guard !clearingCache else { return }
        clearingCache = true
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
            clearingCache = false
            statusBanner = "웹 캐시를 정리했습니다. (쿠키·로그인 유지)"
            if AppLockSettings.isHapticsEnabled {
                let generator = UINotificationFeedbackGenerator()
                generator.prepare()
                generator.notificationOccurred(.success)
            }
            refreshDiagnostics()
        }
    }

    private func triggerSelectionHaptic() {
        guard AppLockSettings.isHapticsEnabled else { return }
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }

    /// Reads the process physical memory footprint (`phys_footprint`) in MiB via Darwin `task_vm_info`.
    private static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        let initialCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        var count = initialCount
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(initialCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}

private struct DiagnosticTile: View {
    let icon: String
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
    }
}
