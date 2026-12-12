import AppKit
import LocalAuthentication
import SwiftUI

/// Manages Touch ID / macOS login password lock via `LocalAuthentication`
/// (`.deviceOwnerAuthentication`). Automatically locks on launch (when enabled),
/// on screen sleep / system lock, or manually on demand.
@MainActor
final class MacAppLockManager: ObservableObject {
    static let shared = MacAppLockManager()

    @Published var isLocked: Bool = false
    @Published var isAuthenticating: Bool = false
    @Published var authError: String? = nil

    private var screenSleepObserver: NSObjectProtocol?
    private var screenLockObserver: NSObjectProtocol?

    private init() {
        // Read default directly so we don't trigger recursive initialization with MacServerStore.shared.
        self.isLocked = UserDefaults.standard.bool(forKey: "mac_app_lock_enabled")

        screenSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lockIfEnabled()
            }
        }

        screenLockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lockIfEnabled()
            }
        }
    }

    var biometryDisplayName: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "macOS 암호"
        }
    }

    var biometryIconName: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.fill"
        }
    }

    var unlockButtonTitle: String {
        "\(biometryDisplayName)로 잠금 해제"
    }

    func syncWithSetting(enabled: Bool) {
        if !enabled {
            isLocked = false
            authError = nil
        }
    }

    func lockIfEnabled() {
        guard MacServerStore.shared.appLockEnabled else { return }
        isLocked = true
        authError = nil
    }

    func lockNow() {
        guard MacServerStore.shared.appLockEnabled else { return }
        isLocked = true
        authError = nil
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
                isLocked = false
                authError = nil
            } else {
                authError = evalError?.localizedDescription ?? "이 Mac에서 인증을 사용할 수 없습니다."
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

/// Full-window Touch ID / macOS login password lock overlay.
struct MacAppLockOverlay: View {
    @ObservedObject var manager: MacAppLockManager

    var body: some View {
        ZStack {
            Color.black.opacity(0.84)
                .ignoresSafeArea()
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
                                .controlSize(.small)
                        } else {
                            Image(systemName: manager.biometryIconName)
                        }
                        Text(manager.isAuthenticating ? "인증 중…" : manager.unlockButtonTitle)
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(manager.isAuthenticating)
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.204, green: 0.827, blue: 0.600))
                .padding(.top, 4)
            }
            .padding(28)
            .frame(maxWidth: 360)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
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
