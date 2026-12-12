import Foundation
import SwiftUI

/// A named PocketRisu / RisuAI server endpoint saved by the user.
struct ServerProfile: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var urlString: String

    init(id: UUID = UUID(), name: String, urlString: String) {
        self.id = id
        self.name = name
        self.urlString = urlString
    }

    var parsedURL: URL? {
        MacServerStore.parseServer(urlString)
    }
}

/// Manages multiple server profiles and native macOS preferences in `UserDefaults`.
@MainActor
final class MacServerStore: ObservableObject {
    static let shared = MacServerStore()

    private enum Keys {
        static let profiles = "mac_server_profiles_v1"
        static let activeProfileID = "mac_active_profile_id_v1"
        static let showThoughtPreview = "mac_show_thought_preview"
        static let appLockEnabled = "mac_app_lock_enabled"
        static let globalHotkeyEnabled = "mac_global_hotkey_enabled"
        static let preventAppNap = "mac_prevent_app_nap"
    }

    @Published var profiles: [ServerProfile] {
        didSet { persistProfiles() }
    }

    @Published var activeProfileID: UUID? {
        didSet {
            if let id = activeProfileID {
                UserDefaults.standard.set(id.uuidString, forKey: Keys.activeProfileID)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.activeProfileID)
            }
        }
    }

    @Published var showThoughtPreview: Bool {
        didSet { UserDefaults.standard.set(showThoughtPreview, forKey: Keys.showThoughtPreview) }
    }

    @Published var appLockEnabled: Bool {
        didSet {
            UserDefaults.standard.set(appLockEnabled, forKey: Keys.appLockEnabled)
            MacAppLockManager.shared.syncWithSetting(enabled: appLockEnabled)
        }
    }

    @Published var globalHotkeyEnabled: Bool {
        didSet {
            UserDefaults.standard.set(globalHotkeyEnabled, forKey: Keys.globalHotkeyEnabled)
            MacHotKeyManager.shared.setEnabled(globalHotkeyEnabled)
        }
    }

    @Published var preventAppNap: Bool {
        didSet {
            UserDefaults.standard.set(preventAppNap, forKey: Keys.preventAppNap)
            MacGenerationTracker.shared.syncAppNapAssertion()
        }
    }

    private init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            Keys.showThoughtPreview: true,
            Keys.appLockEnabled: false,
            Keys.globalHotkeyEnabled: true,
            Keys.preventAppNap: true,
        ])

        var loadedProfiles: [ServerProfile] = []
        if let data = defaults.data(forKey: Keys.profiles),
           let decoded = try? JSONDecoder().decode([ServerProfile].self, from: data) {
            loadedProfiles = decoded
        }

        let savedActiveID = defaults.string(forKey: Keys.activeProfileID).flatMap(UUID.init(uuidString:))
        self.profiles = loadedProfiles
        if let savedActiveID, loadedProfiles.contains(where: { $0.id == savedActiveID }) {
            self.activeProfileID = savedActiveID
        } else {
            self.activeProfileID = loadedProfiles.first?.id
        }

        self.showThoughtPreview = defaults.object(forKey: Keys.showThoughtPreview) as? Bool ?? true
        self.appLockEnabled = defaults.bool(forKey: Keys.appLockEnabled)
        self.globalHotkeyEnabled = defaults.object(forKey: Keys.globalHotkeyEnabled) as? Bool ?? true
        self.preventAppNap = defaults.object(forKey: Keys.preventAppNap) as? Bool ?? true
    }

    var activeProfile: ServerProfile? {
        if let id = activeProfileID, let match = profiles.first(where: { $0.id == id }) {
            return match
        }
        return profiles.first
    }

    var activeURL: URL? {
        activeProfile?.parsedURL
    }

    func selectProfile(id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        if activeProfileID != id {
            MacGenerationTracker.shared.pageWasLost(allowRecovery: false)
            activeProfileID = id
        }
    }

    func selectProfile(atIndex index: Int) {
        guard index >= 0, index < profiles.count else { return }
        selectProfile(id: profiles[index].id)
    }

    @discardableResult
    func addProfile(name: String, urlString: String, activate: Bool = true) -> ServerProfile? {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Self.parseServer(trimmedURL) else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? Self.defaultProfileName(for: parsed) : String(trimmedName.prefix(40))
        let profile = ServerProfile(name: finalName, urlString: parsed.absoluteString)
        profiles.append(profile)
        if activate || activeProfileID == nil {
            MacGenerationTracker.shared.pageWasLost(allowRecovery: false)
            activeProfileID = profile.id
        }
        return profile
    }

    @discardableResult
    func updateProfile(id: UUID, name: String, urlString: String) -> Bool {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Self.parseServer(trimmedURL),
              let idx = profiles.firstIndex(where: { $0.id == id }) else { return false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? Self.defaultProfileName(for: parsed) : String(trimmedName.prefix(40))
        let urlChanged = profiles[idx].urlString != parsed.absoluteString
        profiles[idx].name = finalName
        profiles[idx].urlString = parsed.absoluteString
        if urlChanged && activeProfileID == id {
            MacGenerationTracker.shared.pageWasLost(allowRecovery: false)
        }
        return true
    }

    func deleteProfile(id: UUID) {
        guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = activeProfileID == id
        profiles.remove(at: idx)
        if wasActive {
            MacGenerationTracker.shared.pageWasLost(allowRecovery: false)
            activeProfileID = profiles.first?.id
        }
    }

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Keys.profiles)
        }
    }

    nonisolated static func parseServer(_ input: String) -> URL? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }
        if !raw.contains("://") {
            let lower = raw.lowercased()
            let isLocal = lower.hasPrefix("localhost")
                || lower.hasPrefix("127.")
                || lower.hasPrefix("192.168.")
                || lower.hasPrefix("10.")
                || lower.hasPrefix("100.")
                || lower.hasPrefix("172.")
            raw = (isLocal ? "http://" : "https://") + raw
        }
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    nonisolated static func defaultProfileName(for url: URL) -> String {
        let host = url.host ?? "PocketRisu"
        if host.lowercased().contains("risuai.xyz") {
            return "원본 RisuAI"
        }
        if let port = url.port {
            if port == 6131 { return "스테이징 (6131)" }
            if port == 6001 { return "프로덕션 (6001)" }
            return "\(host):\(port)"
        }
        return host
    }
}
