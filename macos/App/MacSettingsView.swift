import AppKit
import Darwin
import Foundation
import SwiftUI
import UserNotifications
import WebKit

/// Checks GitHub Releases (`Sallos725/PocketRisu-App`) for a newer macOS release.
@MainActor
enum MacUpdateChecker {
    struct Release: Equatable, Identifiable {
        var id: String { tag }
        let tag: String
        let version: String
        let htmlURL: URL
        let dmgURL: URL?
        let notes: String
    }

    enum CheckResult: Equatable {
        case updateAvailable(Release)
        case upToDate(String)
        case failed
    }

    private static let latestAPI = URL(string: "https://api.github.com/repos/Sallos725/PocketRisu-App/releases/latest")!
    private static let releasesPage = URL(string: "https://github.com/Sallos725/PocketRisu-App/releases/latest")!
    private static let resumeCooldown: TimeInterval = 30 * 60
    private static let lastCheckKey = "mac_update_last_check_ts"
    private static let skippedTagKey = "mac_update_skipped_tag"

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.1.0"
    }

    static func checkAutomatically(force: Bool = true) async -> Release? {
        if !force {
            let now = Date().timeIntervalSince1970
            let last = UserDefaults.standard.double(forKey: lastCheckKey)
            guard now - last >= resumeCooldown else { return nil }
        }
        guard case .updateAvailable(let release) = await fetch() else { return nil }
        let skipped = UserDefaults.standard.string(forKey: skippedTagKey)
        if skipped == release.tag { return nil }
        return release
    }

    static func checkManually() async -> CheckResult {
        await fetch()
    }

    static func skip(tag: String) {
        UserDefaults.standard.set(tag, forKey: skippedTagKey)
    }

    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    private static func fetch() async -> CheckResult {
        var req = URLRequest(url: latestAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("PocketRisu-macOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return .failed
            }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
            let decoded = try JSONDecoder().decode(GitHubRelease.self, from: data)
            if decoded.draft == true || decoded.prerelease == true {
                return .upToDate(currentVersion)
            }
            let tag = decoded.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty else { return .failed }
            let version = normalize(tag)
            guard isNewer(remote: version, current: currentVersion) else {
                return .upToDate(currentVersion)
            }
            let htmlURL = decoded.htmlUrl.flatMap(URL.init(string:)).flatMap { isAllowedGitHubURL($0) ? $0 : nil } ?? releasesPage
            let dmgURL = decoded.assets?
                .first(where: { $0.name.lowercased().hasSuffix(".dmg") })
                .flatMap { URL(string: $0.browserDownloadUrl) }
                .flatMap { isAllowedGitHubURL($0) ? $0 : nil }
            let notes = (decoded.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return .updateAvailable(Release(tag: tag, version: version, htmlURL: htmlURL, dmgURL: dmgURL, notes: notes))
        } catch {
            return .failed
        }
    }

    private static func isAllowedGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return host == "github.com"
            || host.hasSuffix(".github.com")
            || host == "githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    private static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        if let dash = s.firstIndex(of: "-") { s = String(s[..<dash]) }
        if let plus = s.firstIndex(of: "+") { s = String(s[..<plus]) }
        return s
    }

    static func isNewer(remote: String, current: String) -> Bool {
        let r = normalize(remote).split(separator: ".").map { Int($0) ?? 0 }
        let c = normalize(current).split(separator: ".").map { Int($0) ?? 0 }
        let n = max(r.count, c.count)
        for i in 0..<n {
            let rv = i < r.count ? r[i] : 0
            let cv = i < c.count ? c[i] : 0
            if rv != cv { return rv > cv }
        }
        return false
    }

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadUrl: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadUrl = "browser_download_url"
            }
        }

        let tagName: String
        let htmlUrl: String?
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlUrl = "html_url"
            case body
            case draft
            case prerelease
            case assets
        }
    }
}

// MARK: - Native macOS Settings & Initial Setup Sheet

struct MacSettingsView: View {
    let isInitialSetup: Bool
    @ObservedObject var serverStore: MacServerStore
    let onReload: () -> Void
    var onClose: (() -> Void)? = nil

    @State private var editingProfileID: UUID? = nil
    @State private var draftName: String = ""
    @State private var draftURL: String = ""
    @State private var formError: String? = nil
    @State private var infoMessage: String? = nil
    @State private var notificationsAllowed: Bool? = nil
    @State private var updateStatus: String? = nil
    @State private var checkingUpdate: Bool = false
    @State private var foundUpdate: MacUpdateChecker.Release? = nil

    private let accentEmerald = Color(red: 0.204, green: 0.827, blue: 0.600)

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                headerView
                serverProfilesCard
                if !isInitialSetup {
                    macFeaturesCard
                    toolsAndUpdatesCard
                }
                if let onClose {
                    HStack {
                        Spacer()
                        Button("닫기", action: onClose)
                            .keyboardShortcut(.cancelAction)
                            .buttonStyle(.borderedProminent)
                            .tint(accentEmerald)
                    }
                }
            }
            .frame(maxWidth: 560)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: isInitialSetup ? 540 : 580, minHeight: isInitialSetup ? 440 : 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            let s = await UNUserNotificationCenter.current().notificationSettings()
            notificationsAllowed = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
        }
        .alert(
            "새 업데이트 있음 (\(foundUpdate?.tag ?? ""))",
            isPresented: Binding(
                get: { foundUpdate != nil },
                set: { if !$0 { foundUpdate = nil } }
            ),
            presenting: foundUpdate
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

    private var headerView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(MacGenerationPhase.preparing.color).frame(width: 8, height: 8)
                Circle().fill(MacGenerationPhase.memory.color).frame(width: 8, height: 8)
                Circle().fill(MacGenerationPhase.thinking.color).frame(width: 8, height: 8)
                Circle().fill(MacGenerationPhase.writing.color).frame(width: 8, height: 8)
                Circle().fill(MacGenerationPhase.extras.color).frame(width: 8, height: 8)
            }
            Text(isInitialSetup ? "PocketRisu for macOS 시작하기" : "PocketRisu 설정")
                .font(.title.weight(.bold))
            Text(isInitialSetup
                 ? "PocketRisu 서버 주소 또는 원본 RisuAI(risuai.xyz)를 등록하면 바로 연결됩니다."
                 : "다중 서버 프로필(⌘1/2/3), App Nap 방지, 전역 단축키(⌥Space) 및 Touch ID 잠금을 관리합니다.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var serverProfilesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("서버 프로필", systemImage: "server.rack")
                    .font(.headline)
                Spacer()
                if !serverStore.profiles.isEmpty {
                    Text("⌘1~3 빠른 전환")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !serverStore.profiles.isEmpty {
                VStack(spacing: 8) {
                    ForEach(Array(serverStore.profiles.enumerated()), id: \.element.id) { idx, profile in
                        let isActive = serverStore.activeProfile?.id == profile.id
                        HStack(spacing: 10) {
                            Button {
                                serverStore.selectProfile(id: profile.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isActive ? accentEmerald : .secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(profile.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            if idx < 3 {
                                                Text("⌘\(idx + 1)")
                                                    .font(.caption2.monospaced())
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Text(profile.urlString)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                editingProfileID = profile.id
                                draftName = profile.name
                                draftURL = profile.urlString
                                formError = nil
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .help("프로필 편집")

                            Button(role: .destructive) {
                                if editingProfileID == profile.id {
                                    clearDraft()
                                }
                                serverStore.deleteProfile(id: profile.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("프로필 삭제")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            isActive ? accentEmerald.opacity(0.12) : Color.white.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(isActive ? accentEmerald.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 1)
                        )
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text(editingProfileID == nil ? "새 서버 추가" : "서버 프로필 편집")
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 10) {
                    TextField("프로필 이름 (예: 프로덕션)", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 170)
                    TextField("https://risu.example.com 또는 http://127.0.0.1:6001", text: $draftURL)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveDraftProfile() }
                }

                HStack(spacing: 8) {
                    Button {
                        draftName = "프로덕션 (6001)"
                        draftURL = "http://localhost:6001"
                    } label: {
                        Text("로컬 프로덕션 :6001")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        draftName = "스테이징 (6131)"
                        draftURL = "http://localhost:6131"
                    } label: {
                        Text("로컬 스테이징 :6131")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        draftName = "원본 RisuAI"
                        draftURL = "https://risuai.xyz"
                        if isInitialSetup { saveDraftProfile() }
                    } label: {
                        Label("risuai.xyz", systemImage: "sparkles")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    if editingProfileID != nil {
                        Button("취소") { clearDraft() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }

                    Button {
                        saveDraftProfile()
                    } label: {
                        Text(editingProfileID == nil ? (isInitialSetup ? "연결하고 시작하기" : "추가") : "수정 저장")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accentEmerald)
                    .controlSize(.regular)
                }

                if let formError {
                    Label(formError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Color(red: 0.98, green: 0.45, blue: 0.45))
                }
            }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private var macFeaturesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("macOS 데스크톱 기능", systemImage: "macbook")
                .font(.headline)

            Toggle(isOn: $serverStore.preventAppNap) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("응답 생성 중 App Nap 방지")
                        .font(.body.weight(.medium))
                    Text("창이 최소화되거나 다른 Space에 있어도 AI 스트리밍이 지연되지 않도록 유지합니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(accentEmerald)

            Divider()

            Toggle(isOn: $serverStore.globalHotkeyEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("전역 창 토글 단축키 (⌥Space)")
                        .font(.body.weight(.medium))
                    Text("어느 앱·화면에서든 Option + Space로 PocketRisu 창을 즉시 열거나 숨깁니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(accentEmerald)

            Divider()

            Toggle(isOn: $serverStore.showThoughtPreview) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("메뉴바 팝오버 추론 미리보기 표시")
                        .font(.body.weight(.medium))
                    Text("추론중(thinking) 단계일 때 실시간 추론 1줄 미리보기를 메뉴바 카드에 표시합니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(accentEmerald)

            Divider()

            HStack(alignment: .center) {
                Toggle(isOn: $serverStore.appLockEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("앱 잠금 (Touch ID / macOS 암호)")
                            .font(.body.weight(.medium))
                        Text("앱 실행 및 화면 잠금 복귀 시 Touch ID 또는 로그인 암호 인증을 요구합니다.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(accentEmerald)

                if serverStore.appLockEnabled {
                    Button("지금 잠금") {
                        onClose?()
                        MacAppLockManager.shared.lockNow()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            Divider()

            HStack {
                Text("macOS 알림 권한")
                Spacer()
                Text(notificationsAllowed == true ? "허용됨" : (notificationsAllowed == false ? "꺼짐 (시스템 설정 확인)" : "확인 중"))
                    .font(.subheadline)
                    .foregroundStyle(notificationsAllowed == true ? accentEmerald : .secondary)
            }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private var toolsAndUpdatesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("도구 및 업데이트", systemImage: "wrench.and.screwdriver")
                .font(.headline)

            HStack(spacing: 10) {
                Button {
                    onReload()
                    infoMessage = "페이지를 새로고침했습니다."
                } label: {
                    Label("페이지 새로고침 (⌘R)", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
                    WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
                        infoMessage = "웹 캐시를 비웠습니다. (로그인 세션 유지)"
                    }
                } label: {
                    Label("캐시 비우기", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            if let infoMessage {
                Text(infoMessage)
                    .font(.footnote)
                    .foregroundStyle(accentEmerald)
            }

            Divider()

            HStack {
                Text("앱 버전")
                Spacer()
                Text(updateStatus ?? "v\(MacUpdateChecker.currentVersion) (macOS)")
                    .font(.subheadline)
                    .foregroundStyle(foundUpdate != nil ? accentEmerald : .secondary)
            }

            Button {
                guard !checkingUpdate else { return }
                checkingUpdate = true
                updateStatus = "업데이트 확인 중…"
                Task {
                    let result = await MacUpdateChecker.checkManually()
                    checkingUpdate = false
                    switch result {
                    case .updateAvailable(let release):
                        updateStatus = "새 버전 \(release.tag) 있음"
                        foundUpdate = release
                    case .upToDate(let ver):
                        updateStatus = "최신 버전입니다 (v\(ver))"
                    case .failed:
                        updateStatus = "업데이트 확인 실패"
                    }
                }
            } label: {
                Label(checkingUpdate ? "확인 중…" : "GitHub 업데이트 확인", systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity)
            }
            .disabled(checkingUpdate)
            .buttonStyle(.bordered)
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private func saveDraftProfile() {
        let trimmed = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MacServerStore.parseServer(trimmed) != nil else {
            formError = "올바른 서버 주소를 입력해 주세요. (예: https://risu.example.com 또는 http://localhost:6001)"
            return
        }
        formError = nil
        if let editID = editingProfileID {
            _ = serverStore.updateProfile(id: editID, name: draftName, urlString: trimmed)
            clearDraft()
        } else {
            _ = serverStore.addProfile(name: draftName, urlString: trimmed, activate: true)
            clearDraft()
            if isInitialSetup {
                onClose?()
            }
        }
    }

    private func clearDraft() {
        editingProfileID = nil
        draftName = ""
        draftURL = ""
        formError = nil
    }
}

// MARK: - Quick Utility Sheet (Cmd+K)

struct MacQuickUtilitySheet: View {
    @ObservedObject var serverStore: MacServerStore
    @ObservedObject var tracker: MacGenerationTracker
    let onReload: () -> Void
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    @State private var statusBanner: String? = nil
    @State private var memoryMB: Double = MacQuickUtilitySheet.residentMemoryMB()

    private let accentEmerald = Color(red: 0.204, green: 0.827, blue: 0.600)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("빠른 도구 패널", systemImage: "command")
                    .font(.headline)
                Spacer()
                Text("⌘K")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            // Live diagnostics strip
            HStack(spacing: 12) {
                diagnosticPill(
                    title: "연결 상태",
                    value: tracker.isGenerating ? (tracker.primaryJob?.phase.label ?? "생성중") : "대기중",
                    tint: tracker.isGenerating ? (tracker.primaryJob?.phase.color ?? accentEmerald) : accentEmerald
                )
                diagnosticPill(
                    title: "App Nap",
                    value: tracker.isAppNapPrevented ? "방지 활성" : (serverStore.preventAppNap ? "자동 대기" : "꺼짐"),
                    tint: tracker.isAppNapPrevented ? MacGenerationPhase.thinking.color : .secondary
                )
                diagnosticPill(
                    title: "앱 메모리",
                    value: String(format: "%.0f MB", memoryMB),
                    tint: .secondary
                )
            }

            // Quick server profile switcher
            if !serverStore.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("서버 프로필 빠른 전환")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(serverStore.profiles.enumerated()), id: \.element.id) { idx, profile in
                        let active = serverStore.activeProfile?.id == profile.id
                        Button {
                            serverStore.selectProfile(id: profile.id)
                            onClose()
                        } label: {
                            HStack {
                                Image(systemName: active ? "checkmark.circle.fill" : "globe")
                                    .foregroundStyle(active ? accentEmerald : .secondary)
                                Text(profile.name)
                                    .font(.subheadline.weight(active ? .semibold : .regular))
                                Spacer()
                                Text(profile.urlString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if idx < 3 {
                                    Text("⌘\(idx + 1)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(active ? accentEmerald.opacity(0.14) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            // Quick toggles
            VStack(spacing: 8) {
                Toggle("응답 생성 중 App Nap 방지", isOn: $serverStore.preventAppNap)
                    .tint(accentEmerald)
                Toggle("메뉴바 추론 미리보기 표시", isOn: $serverStore.showThoughtPreview)
                    .tint(accentEmerald)
                Toggle("전역 창 토글 단축키 (⌥Space)", isOn: $serverStore.globalHotkeyEnabled)
                    .tint(accentEmerald)
                Toggle("Touch ID / 암호 앱 잠금", isOn: $serverStore.appLockEnabled)
                    .tint(accentEmerald)
            }
            .font(.subheadline)

            Divider()

            // Quick actions
            HStack(spacing: 10) {
                Button {
                    onReload()
                    onClose()
                } label: {
                    Label("새로고침", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
                    WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
                        statusBanner = "웹 캐시를 비웠습니다."
                        memoryMB = Self.residentMemoryMB()
                    }
                } label: {
                    Label("캐시 비우기", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    onClose()
                    onOpenSettings()
                } label: {
                    Label("전체 설정", systemImage: "gearshape")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(accentEmerald)
            }

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(accentEmerald)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            memoryMB = Self.residentMemoryMB()
        }
    }

    private func diagnosticPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private static func residentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }
}
