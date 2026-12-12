import SwiftUI
import UIKit
import WebKit

struct WebView: UIViewRepresentable {
    let url: URL
    let strongKeepAlive: Bool
    let reloadToken: Int
    @Binding var loadError: String?
    @Binding var isLoading: Bool
    var onQuickUtilityRequested: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(home: url,
                    onLoadError: { loadError = $0 },
                    onLoadingChanged: { isLoading = $0 },
                    onQuickUtilityRequested: onQuickUtilityRequested)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.preferredContentMode = .recommended
        // Without a Safari-like name Google refuses to sign in inside a web view
        // ("disallowed_useragent"), and the server sits behind Google login.
        // On iPadOS (.recommended = desktop mode), Safari omits Mobile/15E148.
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let safariVer = "\(os.majorVersion).\(os.minorVersion)"
        if UIDevice.current.userInterfaceIdiom == .pad {
            config.applicationNameForUserAgent = "Version/\(safariVer) Safari/605.1.15"
        } else {
            config.applicationNameForUserAgent = "Version/\(safariVer) Mobile/15E148 Safari/604.1"
        }

        let allowedOrigin = Self.normalizedOrigin(of: url)
        let controller = config.userContentController
        controller.add(WeakMessageHandler(context.coordinator), name: "pocketrisu")
        controller.addUserScript(WKUserScript(source: BridgeScript.source(strongKeepAlive: strongKeepAlive,
                                                                          allowedOrigin: allowedOrigin),
                                              injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true))

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = false
        // Edge-to-edge under Dynamic Island and home indicator; the web page
        // uses viewport-fit=cover and env(safe-area-inset-*) for inset layout.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.webView = webView
        context.coordinator.attachNativeHandlers()

        let leftEdge = UIScreenEdgePanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleEdgeSwipe(_:))
        )
        leftEdge.edges = .left
        leftEdge.delegate = context.coordinator
        webView.addGestureRecognizer(leftEdge)

        let rightEdge = UIScreenEdgePanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleEdgeSwipe(_:))
        )
        rightEdge.edges = .right
        rightEdge.delegate = context.coordinator
        webView.addGestureRecognizer(rightEdge)

        let threeFingerTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleThreeFingerTap(_:))
        )
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.numberOfTapsRequired = 1
        threeFingerTap.cancelsTouchesInView = false
        threeFingerTap.delaysTouchesBegan = false
        threeFingerTap.delaysTouchesEnded = false
        threeFingerTap.delegate = context.coordinator
        webView.addGestureRecognizer(threeFingerTap)

        DispatchQueue.main.async { context.coordinator.onLoadingChanged(true) }
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onLoadError = { loadError = $0 }
        context.coordinator.onLoadingChanged = { isLoading = $0 }
        context.coordinator.onQuickUtilityRequested = onQuickUtilityRequested
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            DispatchQueue.main.async { context.coordinator.onLoadingChanged(true) }
            if let current = uiView.url, current.scheme == "http" || current.scheme == "https" {
                uiView.reload()
            } else {
                uiView.load(URLRequest(url: url))
            }
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate, UIGestureRecognizerDelegate {
        let home: URL
        var onLoadError: (String?) -> Void
        var onLoadingChanged: (Bool) -> Void
        var onQuickUtilityRequested: () -> Void
        var lastReloadToken = 0
        weak var webView: WKWebView?
        private var downloads: [ObjectIdentifier: URL] = [:]
        private var pendingOpenJobId: String?
        private var pendingOpenChar: (chaId: String, chatId: String)?
        private var activePhotoSavers: [ObjectIdentifier: PhotoSaveHelper] = [:]

        init(home: URL,
             onLoadError: @escaping (String?) -> Void,
             onLoadingChanged: @escaping (Bool) -> Void,
             onQuickUtilityRequested: @escaping () -> Void) {
            self.home = home
            self.onLoadError = onLoadError
            self.onLoadingChanged = onLoadingChanged
            self.onQuickUtilityRequested = onQuickUtilityRequested
        }

        func attachNativeHandlers() {
            GenerationTracker.shared.onStopRequested = { [weak self] jobId in
                self?.evaluateBridgeCommand(fn: "__pocketRisuStopGeneration", arg: jobId)
            }
            GenerationTracker.shared.onRerollRequested = { [weak self] jobId in
                self?.evaluateBridgeCommand(fn: "__pocketRisuRerollGeneration", arg: jobId)
            }
            GenerationTracker.shared.onOpenChatRequested = { [weak self] jobId in
                self?.openChat(jobId)
            }
            GenerationTracker.shared.onOpenCharRequested = { [weak self] chaId, chatId in
                self?.openChar(chaId: chaId, chatId: chatId)
            }
            GenerationTracker.shared.onPollRequested = { [weak self] in
                self?.webView?.evaluateJavaScript(
                    "window.__pocketRisuPollProgress && window.__pocketRisuPollProgress()",
                    completionHandler: nil
                )
            }
        }

        // MARK: Edge-swipe gestures (mobile drawer)

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleEdgeSwipe(_ recognizer: UIScreenEdgePanGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            let translation = recognizer.translation(in: view)
            guard abs(translation.x) >= 44, abs(translation.x) > abs(translation.y) * 1.25 else { return }
            let direction: String?
            if recognizer.edges == .left && translation.x > 0 {
                direction = "right"
            } else if recognizer.edges == .right && translation.x < 0 {
                direction = "left"
            } else {
                direction = nil
            }
            guard let direction else { return }
            if AppLockSettings.isHapticsEnabled {
                let generator = UISelectionFeedbackGenerator()
                generator.selectionChanged()
            }
            evaluateBridgeCommand(fn: "__pocketRisuEdgeSwipe", arg: direction)
        }

        @objc func handleThreeFingerTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            if AppLockSettings.isHapticsEnabled {
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.prepare()
                generator.impactOccurred()
            }
            onQuickUtilityRequested()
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
            evaluateBridgeCommand(fn: "__pocketRisuOpenChar", args: [chaId, chatId])
        }

        private func evaluateBridgeCommand(fn: String, arg: String) {
            evaluateBridgeCommand(fn: fn, args: [arg])
        }

        private func evaluateBridgeCommand(fn: String, args: [String]) {
            guard let wv = webView else { return }
            var encoded: [String] = []
            encoded.reserveCapacity(args.count)
            for arg in args {
                guard let data = try? JSONEncoder().encode(arg),
                      let quoted = String(data: data, encoding: .utf8) else { return }
                encoded.append(quoted)
            }
            wv.evaluateJavaScript("window.\(fn) && window.\(fn)(\(encoded.joined(separator: ", ")))", completionHandler: nil)
        }

        // Page → app (server origin, main frame only)
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  Self.matchesOrigin(message.frameInfo.securityOrigin, home: home),
                  let body = message.body as? [String: Any] else { return }
            if let type = body["type"] as? String, type == "image-action" {
                MainActor.assumeIsolated { self.handleImageAction(body) }
                return
            }
            MainActor.assumeIsolated { GenerationTracker.shared.handle(body) }
        }

        // MARK: Long-press image save / share / copy

        private func handleImageAction(_ body: [String: Any]) {
            guard let src = body["src"] as? String, !src.isEmpty else { return }
            let alt = (body["alt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            if AppLockSettings.isHapticsEnabled {
                let generator = UIImpactFeedbackGenerator(style: .medium)
                generator.prepare()
                generator.impactOccurred()
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let image = await self.loadImage(from: src) else {
                    let alert = UIAlertController(
                        title: "이미지를 불러올 수 없습니다",
                        message: "이미지 데이터를 가져오지 못했습니다.",
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: "확인", style: .default))
                    self.present(alert) {}
                    return
                }
                self.presentImageActionSheet(image: image, alt: alt)
            }
        }

        private func loadImage(from src: String) async -> UIImage? {
            if src.lowercased().hasPrefix("data:") {
                guard let data = Self.decodeDataURL(src) else { return nil }
                return UIImage(data: data)
            }
            guard let imageURL = URL(string: src),
                  let scheme = imageURL.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return nil
            }
            var request = URLRequest(url: imageURL)
            request.timeoutInterval = 15
            request.setValue(home.absoluteString, forHTTPHeaderField: "Referer")
            let allCookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            let matching = Self.cookiesForURL(imageURL, from: allCookies)
            for (header, value) in HTTPCookie.requestHeaderFields(with: matching) {
                request.setValue(value, forHTTPHeaderField: header)
            }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    return nil
                }
                return UIImage(data: data)
            } catch {
                return nil
            }
        }

        private func presentImageActionSheet(image: UIImage, alt: String) {
            let title = alt.isEmpty ? "이미지" : String(alt.prefix(40))
            let sheet = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: "사진에 저장", style: .default) { [weak self] _ in
                self?.saveImageToPhotos(image)
            })
            sheet.addAction(UIAlertAction(title: "공유", style: .default) { [weak self] _ in
                guard let self else { return }
                let share = UIActivityViewController(activityItems: [image], applicationActivities: nil)
                self.presentAfterTransition(share)
            })
            sheet.addAction(UIAlertAction(title: "복사", style: .default) { _ in
                UIPasteboard.general.image = image
                if AppLockSettings.isHapticsEnabled {
                    let generator = UINotificationFeedbackGenerator()
                    generator.prepare()
                    generator.notificationOccurred(.success)
                }
            })
            sheet.addAction(UIAlertAction(title: "취소", style: .cancel))
            present(sheet) {}
        }

        private func saveImageToPhotos(_ image: UIImage) {
            let helper = PhotoSaveHelper { [weak self] saver, error in
                Task { @MainActor in
                    guard let self else { return }
                    self.activePhotoSavers.removeValue(forKey: ObjectIdentifier(saver))
                    if let error {
                        if AppLockSettings.isHapticsEnabled {
                            let generator = UINotificationFeedbackGenerator()
                            generator.notificationOccurred(.error)
                        }
                        let alert = UIAlertController(
                            title: "사진 저장 실패",
                            message: error.localizedDescription,
                            preferredStyle: .alert
                        )
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            alert.addAction(UIAlertAction(title: "설정 열기", style: .default) { _ in
                                UIApplication.shared.open(settingsURL)
                            })
                        }
                        alert.addAction(UIAlertAction(title: "확인", style: .cancel))
                        self.present(alert) {}
                    } else if AppLockSettings.isHapticsEnabled {
                        let generator = UINotificationFeedbackGenerator()
                        generator.prepare()
                        generator.notificationOccurred(.success)
                    }
                }
            }
            activePhotoSavers[ObjectIdentifier(helper)] = helper
            UIImageWriteToSavedPhotosAlbum(
                image,
                helper,
                #selector(PhotoSaveHelper.image(_:didFinishSavingWithError:contextInfo:)),
                nil
            )
        }

        private static func decodeDataURL(_ raw: String) -> Data? {
            guard raw.lowercased().hasPrefix("data:"),
                  let comma = raw.firstIndex(of: ",") else { return nil }
            let meta = raw[raw.index(raw.startIndex, offsetBy: 5)..<comma].lowercased()
            let payload = String(raw[raw.index(after: comma)...])
            if meta.contains(";base64") {
                return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
            }
            return payload.removingPercentEncoding?.data(using: .utf8)
        }

        private static func cookiesForURL(_ url: URL, from allCookies: [HTTPCookie]) -> [HTTPCookie] {
            guard let host = url.host?.lowercased() else { return [] }
            let path = url.path.isEmpty ? "/" : url.path
            let isSecure = url.scheme?.lowercased() == "https"
            let now = Date()
            return allCookies.filter { cookie in
                if let exp = cookie.expiresDate, exp < now { return false }
                if cookie.isSecure && !isSecure { return false }
                let domain = cookie.domain.lowercased()
                let hostMatches: Bool
                if domain.hasPrefix(".") {
                    let trimmed = String(domain.dropFirst())
                    hostMatches = host == trimmed || host.hasSuffix(domain)
                } else {
                    hostMatches = host == domain || host.hasSuffix(".\(domain)")
                }
                guard hostMatches else { return false }
                return path.hasPrefix(cookie.path)
            }
        }

        // The web process was killed (memory pressure while in the background).
        // The server kept generating; reloading lets the page recover the answer.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            MainActor.assumeIsolated { GenerationTracker.shared.pageWasLost() }
            if webView.url != nil { webView.reload() } else { webView.load(URLRequest(url: home)) }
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
            if let pending = pendingOpenChar {
                pendingOpenChar = nil
                evaluateBridgeCommand(fn: "__pocketRisuOpenChar", args: [pending.chaId, pending.chatId])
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
            // WebKitErrorFrameLoadInterruptedByPolicyChange (102): e.g. handoff to WKDownload
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
            onLoadError(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if navigationAction.shouldPerformDownload {
                decisionHandler(.download)
                return
            }
            guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
                decisionHandler(.allow); return
            }
            if !["http", "https", "about", "blob", "data", "javascript"].contains(scheme) {
                if scheme == "risuai" {
                    // OAuth web_message callback (sionyw.com); handled via postMessage.
                    decisionHandler(.cancel); return
                }
                // mailto:, tel:, other apps
                UIApplication.shared.open(url)
                decisionHandler(.cancel); return
            }
            // A link the user tapped that leaves the app's server (and isn't part of
            // the Google login) opens in Safari.
            if navigationAction.navigationType == .linkActivated,
               navigationAction.targetFrame?.isMainFrame ?? true,
               !isInApp(url) {
                UIApplication.shared.open(url)
                decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
            if let http = navigationResponse.response as? HTTPURLResponse,
               let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
               disposition.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment") {
                decisionHandler(.download); return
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

        // MARK: Popups (target=_blank, window.open)

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url, url.absoluteString != "about:blank" {
                let scheme = url.scheme?.lowercased() ?? ""
                if !["http", "https"].contains(scheme) || !isInApp(url) {
                    UIApplication.shared.open(url)
                    return nil
                }
            }
            // Keep window.opener alive inside a modal WKWebView for Risu Account / OAuth web_message popups.
            let popup = WKWebView(frame: .zero, configuration: configuration)
            popup.uiDelegate = self
            popup.navigationDelegate = self
            popup.isOpaque = false
            popup.backgroundColor = .black
            let hostVC = PopupWebViewController(webView: popup)
            let nav = UINavigationController(rootViewController: hostVC)
            nav.modalPresentationStyle = .pageSheet
            present(nav) {}
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            if webView !== self.webView {
                var responder: UIResponder? = webView
                while let next = responder?.next {
                    if let vc = next as? UIViewController {
                        vc.dismiss(animated: true)
                        return
                    }
                    responder = next
                }
            }
        }

        // MARK: JavaScript dialogs (otherwise alert/confirm/prompt silently do nothing)

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "확인", style: .default) { _ in completionHandler() })
            present(alert, orElse: completionHandler)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "확인", style: .default) { _ in completionHandler(true) })
            present(alert) { completionHandler(false) }
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "확인", style: .default) { [weak alert] _ in
                completionHandler(alert?.textFields?.first?.text)
            })
            present(alert) { completionHandler(nil) }
        }

        // Microphone / camera for getUserMedia: ask once through the system prompt.
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
            decisionHandler(.prompt)
        }

        private func present(_ vc: UIViewController, orElse fallback: @escaping () -> Void) {
            guard let top = Self.topViewController(),
                  top.presentedViewController == nil,
                  !top.isBeingDismissed,
                  !top.isBeingPresented,
                  top.view.window != nil else {
                fallback()
                return
            }
            if let popover = vc.popoverPresentationController, let view = webView {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
            top.present(vc, animated: true)
        }

        /// Presents a view controller once any active action-sheet dismissal completes.
        private func presentAfterTransition(_ vc: UIViewController, attemptsRemaining: Int = 6) {
            present(vc) { [weak self] in
                guard let self, attemptsRemaining > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.presentAfterTransition(vc, attemptsRemaining: attemptsRemaining - 1)
                }
            }
        }

        private static func topViewController() -> UIViewController? {
            let scene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
            var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
            while let presented = top?.presentedViewController, !presented.isBeingDismissed {
                top = presented
            }
            return top
        }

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

        // MARK: Downloads (backups, exported cards…) → share sheet / Save to Files

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("downloads", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = Self.safeFilename(suggestedFilename)
            let dest = dir.appendingPathComponent(name)
            downloads[ObjectIdentifier(download)] = dest
            completionHandler(dest)
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
            let dir = file.deletingLastPathComponent()
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            share.completionWithItemsHandler = { _, _, _, _ in
                try? FileManager.default.removeItem(at: dir)
            }
            present(share) {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            if let file = downloads.removeValue(forKey: ObjectIdentifier(download)) {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            }
            let alert = UIAlertController(title: "다운로드 실패", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "확인", style: .default))
            present(alert) {}
        }

        private static func safeFilename(_ raw: String) -> String {
            let base = URL(fileURLWithPath: raw).lastPathComponent
            let cleaned = base.replacingOccurrences(of: "[\\\\/:*?\"<>|\\u0000-\\u001f]", with: "_", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty || cleaned == "." || cleaned == ".." { return "download" }
            return cleaned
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

/// WKUserContentController retains its handlers; this breaks the cycle.
@MainActor
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// Hosts OAuth / Risu Account `window.open` popups while preserving `window.opener.postMessage`.
@MainActor
private final class PopupWebViewController: UIViewController {
    private let popupWebView: WKWebView

    init(webView: WKWebView) {
        self.popupWebView = webView
        super.init(nibName: nil, bundle: nil)
        self.title = "로그인 / 인증"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "닫기",
            style: .done,
            target: self,
            action: #selector(closeTapped)
        )
        popupWebView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(popupWebView)
        NSLayoutConstraint.activate([
            popupWebView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            popupWebView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            popupWebView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            popupWebView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }
}

/// Bridges `UIImageWriteToSavedPhotosAlbum`'s Obj-C selector callback to a Swift closure.
private final class PhotoSaveHelper: NSObject {
    private var completion: ((PhotoSaveHelper, Error?) -> Void)?

    init(completion: @escaping (PhotoSaveHelper, Error?) -> Void) {
        self.completion = completion
    }

    @objc func image(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer?) {
        let cb = completion
        completion = nil
        cb?(self, error)
    }
}
