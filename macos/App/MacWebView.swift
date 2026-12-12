import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// AppKit `WKWebView` wrapper for macOS 14+ with full Bridge Protocol v2.1 parity,
/// native `NSOpenPanel` file upload support (`.charx`, `.risum`, `.png`, etc.),
/// `NSSavePanel` downloads, OAuth popup windows, and `NSAlert` JS dialogs.
struct MacWebView: NSViewRepresentable {
    let url: URL
    let reloadToken: Int
    @Binding var loadError: String?
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(
            home: url,
            onLoadError: { loadError = $0 },
            onLoadingChanged: { isLoading = $0 }
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop

        // Desktop Safari User-Agent so Google / Cloudflare / OAuth flows accept the WebView.
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let safariVer = "\(os.majorVersion).\(os.minorVersion)"
        config.applicationNameForUserAgent = "Version/\(safariVer) Safari/605.1.15"

        let allowedOrigin = Self.normalizedOrigin(of: url)
        let controller = config.userContentController
        controller.add(WeakMacMessageHandler(context.coordinator), name: "pocketrisu")
        controller.addUserScript(
            WKUserScript(
                source: MacBridgeScript.source(allowedOrigin: allowedOrigin),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = true
        webView.underPageBackgroundColor = .black
        #if DEBUG
        webView.isInspectable = true
        #endif

        context.coordinator.webView = webView
        context.coordinator.attachNativeHandlers()

        DispatchQueue.main.async {
            context.coordinator.onLoadingChanged(true)
        }
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.onLoadError = { loadError = $0 }
        context.coordinator.onLoadingChanged = { isLoading = $0 }
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            DispatchQueue.main.async {
                context.coordinator.onLoadingChanged(true)
            }
            if let current = nsView.url, current.scheme == "http" || current.scheme == "https" {
                nsView.reload()
            } else {
                nsView.load(URLRequest(url: url))
            }
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate {
        let home: URL
        var onLoadError: (String?) -> Void
        var onLoadingChanged: (Bool) -> Void
        var lastReloadToken = 0
        weak var webView: WKWebView?

        private var downloads: [ObjectIdentifier: URL] = [:]
        private var popupWindows: [ObjectIdentifier: NSWindow] = [:]
        private var pendingOpenJobId: String?
        private var pendingOpenChar: (chaId: String, chatId: String)?

        init(home: URL, onLoadError: @escaping (String?) -> Void, onLoadingChanged: @escaping (Bool) -> Void) {
            self.home = home
            self.onLoadError = onLoadError
            self.onLoadingChanged = onLoadingChanged
        }

        func attachNativeHandlers() {
            let tracker = MacGenerationTracker.shared
            tracker.onStopRequested = { [weak self] jobId in
                self?.evaluateBridgeCommand(fn: "__pocketRisuStopGeneration", arg: jobId)
            }
            tracker.onRerollRequested = { [weak self] jobId in
                self?.evaluateBridgeCommand(fn: "__pocketRisuRerollGeneration", arg: jobId)
            }
            tracker.onOpenChatRequested = { [weak self] jobId in
                self?.openChat(jobId)
            }
            tracker.onOpenCharRequested = { [weak self] chaId, chatId in
                self?.openChar(chaId: chaId, chatId: chatId)
            }
            tracker.onPollRequested = { [weak self] in
                self?.webView?.evaluateJavaScript(
                    "window.__pocketRisuPollProgress && window.__pocketRisuPollProgress()",
                    completionHandler: nil
                )
            }
        }

        private func openChat(_ jobId: String) {
            guard let wv = webView, !wv.isLoading else {
                pendingOpenJobId = jobId
                return
            }
            evaluateBridgeCommand(fn: "__pocketRisuOpenChat", arg: jobId)
        }

        private func openChar(chaId: String, chatId: String) {
            guard let wv = webView, !wv.isLoading else {
                pendingOpenChar = (chaId, chatId)
                return
            }
            evaluateBridgeCommand(fn: "__pocketRisuOpenChar", arg1: chaId, arg2: chatId)
        }

        private func evaluateBridgeCommand(fn: String, arg: String) {
            guard let wv = webView,
                  let data = try? JSONEncoder().encode(arg),
                  let quoted = String(data: data, encoding: .utf8) else { return }
            wv.evaluateJavaScript("window.\(fn) && window.\(fn)(\(quoted))", completionHandler: nil)
        }

        private func evaluateBridgeCommand(fn: String, arg1: String, arg2: String) {
            guard let wv = webView,
                  let data1 = try? JSONEncoder().encode(arg1),
                  let data2 = try? JSONEncoder().encode(arg2),
                  let q1 = String(data: data1, encoding: .utf8),
                  let q2 = String(data: data2, encoding: .utf8) else { return }
            wv.evaluateJavaScript("window.\(fn) && window.\(fn)(\(q1), \(q2))", completionHandler: nil)
        }

        // MARK: Page → Native Bridge

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  Self.matchesOrigin(message.frameInfo.securityOrigin, home: home),
                  let body = message.body as? [String: Any] else { return }

            if (body["type"] as? String) == "image-action", let src = body["src"] as? String {
                handleImageSaveAction(src: src, alt: body["alt"] as? String ?? "")
                return
            }

            MacGenerationTracker.shared.handle(body)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            MacGenerationTracker.shared.pageWasLost()
            if webView.url != nil {
                webView.reload()
            } else {
                webView.load(URLRequest(url: home))
            }
        }

        // MARK: Navigation

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            onLoadError(nil)
            onLoadingChanged(false)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            onLoadError(nil)
            onLoadingChanged(false)
            if let jobId = pendingOpenJobId {
                pendingOpenJobId = nil
                evaluateBridgeCommand(fn: "__pocketRisuOpenChat", arg: jobId)
            }
            if let charTarget = pendingOpenChar {
                pendingOpenChar = nil
                evaluateBridgeCommand(fn: "__pocketRisuOpenChar", arg1: charTarget.chaId, arg2: charTarget.chatId)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard webView === self.webView else { return }
            onLoadingChanged(false)
            handleNavigationError(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard webView === self.webView else { return }
            onLoadingChanged(false)
            handleNavigationError(error)
        }

        private func handleNavigationError(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
            onLoadError(error.localizedDescription)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.shouldPerformDownload {
                decisionHandler(.download)
                return
            }
            guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
                decisionHandler(.allow)
                return
            }
            if !["http", "https", "about", "blob", "data", "javascript"].contains(scheme) {
                if scheme == "risuai" {
                    decisionHandler(.cancel)
                    return
                }
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .linkActivated,
               navigationAction.targetFrame?.isMainFrame ?? true,
               !isInApp(url) {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
        ) {
            if let http = navigationResponse.response as? HTTPURLResponse,
               let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
               disposition.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment") {
                decisionHandler(.download)
                return
            }
            decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        private static let inAppDomains = [
            "google.com", "googleusercontent.com", "gstatic.com",
            "cloudflareaccess.com", "github.com", "discord.com",
            "microsoftonline.com", "appleid.apple.com",
            "risuai.xyz", "sionyw.com",
        ]

        private func isInApp(_ url: URL) -> Bool {
            guard let host = url.host?.lowercased() else { return true }
            if host == home.host?.lowercased() { return true }
            return Self.inAppDomains.contains { host == $0 || host.hasSuffix(".\($0)") }
        }

        // MARK: File Upload Panel (`<input type="file">` for .charx, .risum, .png, etc.)

        func webView(
            _ webView: WKWebView,
            runOpenPanelWith parameters: WKOpenPanelParameters,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
        ) {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = parameters.allowsDirectories
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.resolvesAliases = true
            panel.prompt = "선택"

            if let window = webView.window {
                panel.beginSheetModal(for: window) { response in
                    MainActor.assumeIsolated {
                        completionHandler(response == .OK ? panel.urls : nil)
                    }
                }
            } else {
                panel.begin { response in
                    MainActor.assumeIsolated {
                        completionHandler(response == .OK ? panel.urls : nil)
                    }
                }
            }
        }

        // MARK: Popups (target=_blank, OAuth window.open)

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url, url.absoluteString != "about:blank" {
                let scheme = url.scheme?.lowercased() ?? ""
                if !["http", "https"].contains(scheme) || !isInApp(url) {
                    NSWorkspace.shared.open(url)
                    return nil
                }
            }

            let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 540, height: 680), configuration: configuration)
            popup.uiDelegate = self
            popup.navigationDelegate = self
            popup.underPageBackgroundColor = .black

            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 540, height: 680),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "PocketRisu · 로그인 / 인증"
            window.isReleasedWhenClosed = false
            window.contentView = popup
            window.center()
            window.makeKeyAndOrderFront(nil)
            popupWindows[ObjectIdentifier(popup)] = window
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            if let popupWindow = popupWindows.removeValue(forKey: ObjectIdentifier(webView)) {
                popupWindow.close()
            }
        }

        // MARK: JavaScript Dialogs (NSAlert)

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable () -> Void
        ) {
            let alert = NSAlert()
            alert.messageText = "PocketRisu"
            alert.informativeText = message
            alert.addButton(withTitle: "확인")
            if let window = webView.window {
                alert.beginSheetModal(for: window) { _ in
                    MainActor.assumeIsolated { completionHandler() }
                }
            } else {
                alert.runModal()
                completionHandler()
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
        ) {
            let alert = NSAlert()
            alert.messageText = "PocketRisu"
            alert.informativeText = message
            alert.addButton(withTitle: "확인")
            alert.addButton(withTitle: "취소")
            if let window = webView.window {
                alert.beginSheetModal(for: window) { response in
                    MainActor.assumeIsolated { completionHandler(response == .alertFirstButtonReturn) }
                }
            } else {
                let response = alert.runModal()
                completionHandler(response == .alertFirstButtonReturn)
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (String?) -> Void
        ) {
            let alert = NSAlert()
            alert.messageText = "PocketRisu"
            alert.informativeText = prompt
            alert.addButton(withTitle: "확인")
            alert.addButton(withTitle: "취소")
            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            input.stringValue = defaultText ?? ""
            alert.accessoryView = input
            if let window = webView.window {
                alert.beginSheetModal(for: window) { response in
                    MainActor.assumeIsolated {
                        completionHandler(response == .alertFirstButtonReturn ? input.stringValue : nil)
                    }
                }
            } else {
                let response = alert.runModal()
                completionHandler(response == .alertFirstButtonReturn ? input.stringValue : nil)
            }
        }

        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
        ) {
            decisionHandler(.prompt)
        }

        // MARK: Downloads (NSSavePanel / ~/Downloads)

        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String,
            completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
        ) {
            let safeName = Self.safeFilename(suggestedFilename)
            let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory

            let panel = NSSavePanel()
            panel.directoryURL = downloadsDir
            panel.nameFieldStringValue = safeName
            panel.canCreateDirectories = true
            panel.prompt = "저장"

            if let window = webView?.window {
                panel.beginSheetModal(for: window) { [weak self] result in
                    MainActor.assumeIsolated {
                        guard result == .OK, let dest = panel.url else {
                            completionHandler(nil)
                            return
                        }
                        self?.downloads[ObjectIdentifier(download)] = dest
                        completionHandler(dest)
                    }
                }
            } else {
                let dest = Self.uniqueDestination(in: downloadsDir, filename: safeName)
                downloads[ObjectIdentifier(download)] = dest
                completionHandler(dest)
            }
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            downloads.removeValue(forKey: ObjectIdentifier(download))
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "다운로드 실패"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "확인")
            if let window = webView?.window {
                alert.beginSheetModal(for: window, completionHandler: nil)
            } else {
                alert.runModal()
            }
        }

        // MARK: Native Image Save Action

        private func handleImageSaveAction(src: String, alt: String) {
            guard let url = URL(string: src, relativeTo: home)?.absoluteURL else { return }
            let scheme = url.scheme?.lowercased() ?? ""
            guard scheme == "http" || scheme == "https" || scheme == "data" else { return }

            let fallbackName = alt.isEmpty ? "pocketrisu-image.png" : "\(Self.safeFilename(alt)).png"
            let suggested = url.lastPathComponent.contains(".") ? Self.safeFilename(url.lastPathComponent) : fallbackName

            let panel = NSSavePanel()
            panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            panel.nameFieldStringValue = suggested
            panel.canCreateDirectories = true
            panel.prompt = "이미지 저장"

            let performSave: (URL) -> Void = { dest in
                Task {
                    do {
                        let data: Data
                        if scheme == "data" {
                            data = try Data(contentsOf: url)
                        } else {
                            let (fetched, _) = try await URLSession.shared.data(from: url)
                            data = fetched
                        }
                        try data.write(to: dest, options: .atomic)
                    } catch {
                        NSLog("[PocketRisuMac] image save failed: \(error)")
                    }
                }
            }

            if let window = webView?.window {
                panel.beginSheetModal(for: window) { response in
                    if response == .OK, let dest = panel.url {
                        performSave(dest)
                    }
                }
            } else {
                panel.begin { response in
                    if response == .OK, let dest = panel.url {
                        performSave(dest)
                    }
                }
            }
        }

        // MARK: Helpers

        private static func matchesOrigin(_ origin: WKSecurityOrigin, home: URL) -> Bool {
            let expectedScheme = (home.scheme ?? "").lowercased()
            let expectedHost = (home.host ?? "").lowercased()
            let originScheme = origin.protocol.lowercased()
            let originHost = origin.host.lowercased()
            guard originScheme == expectedScheme, originHost == expectedHost else { return false }
            let defaultPort = expectedScheme == "https" ? 443 : (expectedScheme == "http" ? 80 : 0)
            let expectedPort = home.port ?? defaultPort
            let originPort = origin.port == 0 ? defaultPort : origin.port
            return originPort == expectedPort
        }

        private static func safeFilename(_ raw: String) -> String {
            let base = URL(fileURLWithPath: raw).lastPathComponent
            let cleaned = base.replacingOccurrences(of: "[\\\\/:*?\"<>|\\u0000-\\u001f]", with: "_", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty || cleaned == "." || cleaned == ".." { return "download" }
            return cleaned
        }

        private static func uniqueDestination(in directory: URL, filename: String) -> URL {
            let fm = FileManager.default
            var candidate = directory.appendingPathComponent(filename)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            let stem = candidate.deletingPathExtension().lastPathComponent
            let ext = candidate.pathExtension
            for idx in 1...999 {
                let name = ext.isEmpty ? "\(stem) (\(idx))" : "\(stem) (\(idx)).\(ext)"
                candidate = directory.appendingPathComponent(name)
                if !fm.fileExists(atPath: candidate.path) { return candidate }
            }
            return directory.appendingPathComponent("\(UUID().uuidString)-\(filename)")
        }
    }

    private static func normalizedOrigin(of url: URL) -> String {
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host ?? "").lowercased()
        let isDefaultPort = (scheme == "https" && url.port == 443) || (scheme == "http" && url.port == 80)
        let port = (url.port != nil && !isDefaultPort) ? ":\(url.port!)" : ""
        return "\(scheme)://\(host)\(port)"
    }
}

/// Breaks the `WKUserContentController` retain cycle.
@MainActor
private final class WeakMacMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
