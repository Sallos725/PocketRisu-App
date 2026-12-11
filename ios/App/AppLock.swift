import LocalAuthentication
import SwiftUI
import UIKit

/// Persistent security & feedback preferences stored in `UserDefaults`.
enum AppLockSettings {
    static let lockEnabledKey = "app_lock_enabled"
    static let privacyBlurEnabledKey = "privacy_blur_enabled"
    static let hapticsEnabledKey = "haptics_enabled"

    static var isLockEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: lockEnabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: lockEnabledKey) }
    }

    static var isPrivacyBlurEnabled: Bool {
        get { UserDefaults.standard.object(forKey: privacyBlurEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: privacyBlurEnabledKey) }
    }

    static var isHapticsEnabled: Bool {
        get { UserDefaults.standard.object(forKey: hapticsEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: hapticsEnabledKey) }
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            lockEnabledKey: false,
            privacyBlurEnabledKey: true,
            hapticsEnabledKey: true,
        ])
    }
}

/// Manages biometric / passcode app lock (`LocalAuthentication`) and
/// background app-switcher privacy blur.
@MainActor
final class AppLockManager: ObservableObject {
    @Published var isLocked: Bool
    @Published var isAuthenticating: Bool = false
    @Published var authError: String? = nil
    @Published var isPrivacyObscured: Bool = false

    private var wasBackgrounded: Bool = false

    init() {
        self.isLocked = AppLockSettings.isLockEnabled
    }

    var biometryDisplayName: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        case .none: return "기기 암호"
        @unknown default: return "생체 인증"
        }
    }

    var unlockButtonTitle: String {
        switch biometryDisplayName {
        case "생체 인증": return "생체 인증으로 잠금 해제"
        default: return "\(biometryDisplayName)로 잠금 해제"
        }
    }

    var biometryIconName: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        case .none: return "lock.fill"
        @unknown default: return "lock.shield.fill"
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isPrivacyObscured = false
            if AppLockSettings.isLockEnabled {
                if wasBackgrounded || isLocked {
                    wasBackgrounded = false
                    isLocked = true
                    authenticateIfNeeded()
                }
            } else {
                wasBackgrounded = false
                isLocked = false
                authError = nil
            }
        case .inactive:
            if !isAuthenticating && (AppLockSettings.isLockEnabled || AppLockSettings.isPrivacyBlurEnabled) {
                isPrivacyObscured = true
            }
        case .background:
            wasBackgrounded = true
            if AppLockSettings.isLockEnabled {
                isLocked = true
                isPrivacyObscured = true
            } else if AppLockSettings.isPrivacyBlurEnabled {
                isPrivacyObscured = true
            }
        @unknown default:
            break
        }
    }

    func refreshSetting() {
        if !AppLockSettings.isLockEnabled {
            isLocked = false
            authError = nil
        }
    }

    func authenticateIfNeeded() {
        guard isLocked, !isAuthenticating else { return }
        authenticate()
    }

    func authenticate() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        authError = nil

        let context = LAContext()
        context.localizedCancelTitle = "취소"

        var evalError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evalError) else {
            isAuthenticating = false
            if let laError = evalError as? LAError, laError.code == .passcodeNotSet {
                // Avoid permanently locking out a device with no passcode configured.
                isLocked = false
                authError = nil
            } else {
                authError = evalError?.localizedDescription ?? "이 기기에서 인증을 사용할 수 없습니다."
            }
            return
        }

        Task { @MainActor in
            do {
                let success = try await context.evaluatePolicy(
                    .deviceOwnerAuthentication,
                    localizedReason: "PocketRisu 잠금을 해제합니다."
                )
                isAuthenticating = false
                if success {
                    isLocked = false
                    authError = nil
                    if AppLockSettings.isHapticsEnabled {
                        let generator = UINotificationFeedbackGenerator()
                        generator.notificationOccurred(.success)
                    }
                }
            } catch {
                isAuthenticating = false
                if let laError = error as? LAError {
                    switch laError.code {
                    case .userCancel, .appCancel, .systemCancel:
                        authError = "잠금 해제가 취소되었습니다."
                    default:
                        authError = laError.localizedDescription
                    }
                } else {
                    authError = error.localizedDescription
                }
            }
        }
    }
}

/// Shown while the app transitions into the background or app switcher when
/// privacy blur or app lock is enabled.
struct PrivacyBlurOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(Color(red: 0.204, green: 0.827, blue: 0.600))
                Text("PocketRisu")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
            }
        }
    }
}

/// Full-screen biometric / passcode unlock overlay.
struct AppLockOverlay: View {
    @ObservedObject var manager: AppLockManager

    var body: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(Color(red: 0.204, green: 0.827, blue: 0.600).opacity(0.16))
                        .frame(width: 72, height: 72)
                    Image(systemName: manager.biometryIconName)
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(Color(red: 0.204, green: 0.827, blue: 0.600))
                }

                VStack(spacing: 6) {
                    Text("PocketRisu 잠김")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    Text("계속하려면 \(manager.biometryDisplayName) 인증이 필요합니다.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let error = manager.authError, !error.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Color(red: 0.98, green: 0.45, blue: 0.45))
                        .multilineTextAlignment(.center)
                }

                Button {
                    manager.authenticate()
                } label: {
                    HStack(spacing: 8) {
                        if manager.isAuthenticating {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Image(systemName: manager.biometryIconName)
                        }
                        Text(manager.isAuthenticating ? "인증 중…" : manager.unlockButtonTitle)
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .disabled(manager.isAuthenticating)
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.204, green: 0.827, blue: 0.600))
                .padding(.top, 4)
            }
            .padding(28)
            .frame(maxWidth: 360)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(Color.white.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
            .padding(24)
        }
        .onAppear {
            manager.authenticateIfNeeded()
        }
    }
}
