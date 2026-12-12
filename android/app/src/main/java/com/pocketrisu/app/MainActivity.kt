package com.pocketrisu.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Debug
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.os.SystemClock
import android.util.Log
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.MimeTypeMap
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import android.text.InputType
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONObject
import kotlin.math.hypot

class MainActivity : ComponentActivity() {
    companion object {
        const val EXTRA_SKIP_LOCK_ONCE = "skip_lock_once"
        const val EXTRA_OPEN_CHA_ID = "open_cha_id"
        const val EXTRA_OPEN_CHAT_ID = "open_chat_id"
        private const val TAG = "PocketRisu"
        private const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT
        private const val BACK_PRESS_WINDOW_MS = 2000L
        private val IN_APP_DOMAINS = listOf(
            "google.com", "googleusercontent.com", "gstatic.com",
            "cloudflareaccess.com", "github.com", "discord.com",
            "microsoftonline.com", "appleid.apple.com",
            "risuai.xyz", "sionyw.com",
        )
    }

    private lateinit var rootFrame: FrameLayout
    private lateinit var container: FrameLayout
    private var webView: WebView? = null
    private var errorOverlay: LinearLayout? = null
    private var errorDetail: TextView? = null
    private var popupOverlay: LinearLayout? = null
    private var popupWebView: WebView? = null
    private var lockOverlay: PinLockView? = null
    private var quickUtilityDialog: AlertDialog? = null
    private var pageLoadFailed = false
    private var pageLoaded = false
    private var pendingOpenJobId: String? = null
    private var pendingOpenChar: Pair<String, String>? = null
    private var lastBackPressedAt = 0L
    private var settings: AppSettings? = null
    private var skipNextLock = false
    private var needsLockOnResume = false
    private var launchedUpdateCheckPending = true
    private lateinit var downloads: Downloads

    // 3-finger simultaneous tap gesture detector state
    private var threeFingerArmed = false
    private var threeFingerTriggered = false
    private var threeFingerFirstDownAt = 0L
    private var threeFingerArmedAt = 0L
    private var threeFingerMaxPointers = 0
    private val threeFingerIds = IntArray(3) { -1 }
    private val threeFingerStartX = FloatArray(3)
    private val threeFingerStartY = FloatArray(3)

    private var fileCallback: ValueCallback<Array<Uri>>? = null
    private var pendingPermission: PermissionRequest? = null

    private val pickFiles = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val callback = fileCallback ?: return@registerForActivityResult
        fileCallback = null
        callback.onReceiveValue(pickedUris(result.resultCode, result.data))
    }

    private val askMicrophone = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val request = pendingPermission ?: return@registerForActivityResult
        pendingPermission = null
        if (granted) request.grant(request.resources) else request.deny()
    }

    private val askNotifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(SystemBarStyle.dark(Color.TRANSPARENT), SystemBarStyle.dark(Color.TRANSPARENT))
        super.onCreate(savedInstanceState)
        AppLock.applySecureFlag(this)
        downloads = Downloads(applicationContext)

        container = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        rootFrame = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            addView(container, FrameLayout.LayoutParams(MATCH, MATCH))
        }
        // Edge to edge: keep the page clear of the bars, the cutout and the keyboard.
        ViewCompat.setOnApplyWindowInsetsListener(rootFrame) { v, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout() or WindowInsetsCompat.Type.ime()
            )
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            WindowInsetsCompat.CONSUMED
        }
        setContentView(rootFrame)

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (lockOverlay != null) {
                    moveTaskToBack(true)
                    return
                }
                if (popupOverlay != null) {
                    val pwv = popupWebView
                    if (pwv != null && pwv.canGoBack()) {
                        pwv.goBack()
                    } else {
                        closePopup()
                    }
                    return
                }
                val wv = webView
                // Never finish: the page (and a generation in it) lives in this activity.
                if (wv != null && wv.canGoBack()) {
                    wv.goBack()
                    return
                }
                val now = SystemClock.elapsedRealtime()
                if (now - lastBackPressedAt < BACK_PRESS_WINDOW_MS) {
                    lastBackPressedAt = 0L
                    moveTaskToBack(true)
                } else {
                    lastBackPressedAt = now
                    // Let the SPA close any open modal/drawer first via Escape.
                    wv?.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ESCAPE))
                    wv?.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ESCAPE))
                    Toast.makeText(this@MainActivity, "한 번 더 뒤로가기하면 백그라운드로 이동합니다.", Toast.LENGTH_SHORT).show()
                }
            }
        })

        GenerationTracker.onRunningChanged = { running -> applyRendererPriority(running) }
        GenerationTracker.onStopRequested = { jobId -> stopJobInPage(jobId) }
        GenerationTracker.onRerollRequested = { jobId -> rerollJobInPage(jobId) }
        handleIncomingIntent(intent)

        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            skipNextLock = true
            askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        }

        showPage()
        if (AppLock.isEnabled(this) && !intent.getBooleanExtra(EXTRA_SKIP_LOCK_ONCE, false)) {
            showLockOverlay(promptBiometric = true)
        }
        UpdateChecker.cleanupOldApks(this)
        maybeCheckUpdate()
    }

    override fun onStart() {
        super.onStart()
        GenerationTracker.appVisible = true
    }

    override fun onStop() {
        GenerationTracker.appVisible = false
        lockOverlay?.cancelBiometric()
        if (AppLock.isEnabled(this) && !skipNextLock) {
            needsLockOnResume = true
            showLockOverlay(promptBiometric = false)
        }
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        AppLock.applySecureFlag(this)
        UpdateChecker.resumePendingInstallIfPermitted(this)
        // Back from 설정 with a new address or keep-alive option: stop old jobs and start the page over.
        val latestSettings = AppSettings.load(this)
        if (latestSettings.requiresWebViewReload(settings)) {
            GenerationTracker.pageWasLost(allowRecovery = false)
            showPage()
        } else {
            settings = latestSettings
        }
        if (skipNextLock) {
            skipNextLock = false
            needsLockOnResume = false
            dismissLockOverlay()
        } else if (needsLockOnResume && AppLock.isEnabled(this)) {
            needsLockOnResume = false
            showLockOverlay(promptBiometric = true)
        } else if (!AppLock.isEnabled(this)) {
            needsLockOnResume = false
            dismissLockOverlay()
        }
        maybeCheckUpdate()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.getBooleanExtra(EXTRA_SKIP_LOCK_ONCE, false)) {
            skipNextLock = true
            needsLockOnResume = false
        }
        handleIncomingIntent(intent)
    }

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (lockOverlay == null && popupOverlay == null && webView != null && quickUtilityDialog?.isShowing != true) {
            observeThreeFingerTap(ev)
        } else if (ev.actionMasked == MotionEvent.ACTION_DOWN || ev.actionMasked == MotionEvent.ACTION_CANCEL) {
            threeFingerArmed = false
            threeFingerMaxPointers = 0
        }
        return super.dispatchTouchEvent(ev)
    }

    override fun onDestroy() {
        GenerationTracker.onRunningChanged = null
        GenerationTracker.onStopRequested = null
        GenerationTracker.onRerollRequested = null
        quickUtilityDialog?.dismiss()
        quickUtilityDialog = null
        closePopup()
        dismissLockOverlay()
        downloads.shutdown()
        destroyWebView()
        super.onDestroy()
    }

    private fun showLockOverlay(promptBiometric: Boolean) {
        val existing = lockOverlay
        if (existing != null) {
            if (promptBiometric) existing.triggerBiometricIfAllowed()
            return
        }
        val view = PinLockView(
            activity = this,
            mode = PinLockView.Mode.UNLOCK,
            titleText = "PocketRisu 잠금",
            subtitleText = "PIN 4자리를 입력해 잠금을 해제하세요.",
            allowBiometric = AppLock.isBiometricEnabled(this),
            allowCancel = false,
            onUnlocked = {
                needsLockOnResume = false
                dismissLockOverlay()
                maybeCheckUpdate()
            },
        )
        lockOverlay = view
        rootFrame.addView(view, FrameLayout.LayoutParams(MATCH, MATCH))
        if (promptBiometric) view.triggerBiometricIfAllowed()
    }

    private fun dismissLockOverlay() {
        lockOverlay?.let {
            it.cancelBiometric()
            rootFrame.removeView(it)
        }
        lockOverlay = null
    }

    private fun maybeCheckUpdate() {
        if (lockOverlay != null || settings?.serverUrl == null) return
        val force = launchedUpdateCheckPending
        launchedUpdateCheckPending = false
        UpdateChecker.checkAutomatically(this, force = force)
    }

    private fun openSettingsActivity() {
        skipNextLock = true
        startActivity(
            Intent(this, SettingsActivity::class.java)
                .putExtra(SettingsActivity.EXTRA_ALREADY_UNLOCKED, lockOverlay == null)
        )
    }

    // ---- page ----

    private fun showPage() {
        val s = AppSettings.load(this)
        settings = s
        destroyWebView()
        container.removeAllViews()
        val url = s.serverUrl
        if (url == null) {
            container.addView(setupView(), FrameLayout.LayoutParams(MATCH, MATCH))
            return
        }
        val wv = createWebView(url, s.strongKeepAlive)
        webView = wv
        pageLoadFailed = false
        pageLoaded = false
        container.addView(wv, FrameLayout.LayoutParams(MATCH, MATCH))
        val overlay = createErrorOverlay()
        errorOverlay = overlay
        container.addView(overlay, FrameLayout.LayoutParams(MATCH, MATCH))
        wv.loadUrl(url.toString())
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun createWebView(home: Uri, strongKeepAlive: Boolean): WebView {
        val wv = WebView(this)
        wv.setBackgroundColor(Color.BLACK)
        WebView.setWebContentsDebuggingEnabled(BuildConfig.DEBUG)
        with(wv.settings) {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            allowFileAccess = false
            allowContentAccess = true
            setSupportMultipleWindows(true) // handled in onCreateWindow so external popups never hijack the chat
            javaScriptCanOpenWindowsAutomatically = true
        }
        ChromeIdentity.apply(wv.settings)
        CookieManager.getInstance().apply {
            setAcceptCookie(true)
            setAcceptThirdPartyCookies(wv, true)
        }

        val origin = AppSettings.originOf(home)
        val script = "window.__pocketRisuStrongKeepAlive = $strongKeepAlive;\n" +
            assets.open("bridge.js").bufferedReader().use { it.readText() }
        val subframeDownloadScript = assets.open("subframe_download.js").bufferedReader().use { it.readText() }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.addWebMessageListener(wv, "pocketrisu", setOf(origin)) { _, message, _, isMainFrame, _ ->
                if (!isMainFrame) return@addWebMessageListener
                val json = try { JSONObject(message.data ?: return@addWebMessageListener) } catch (e: Exception) { return@addWebMessageListener }
                if (json.optString("type") == "recent-chats") {
                    val items = json.optJSONArray("items")
                    if (items != null) {
                        RecentChatsWidgetProvider.saveCachedChats(applicationContext, items.toString())
                        RecentChatsWidgetProvider.requestUpdate(applicationContext)
                    }
                    return@addWebMessageListener
                }
                if (!downloads.handle(json)) GenerationTracker.handle(json)
            }
            // Download-only channel for sandboxed V3 plugin iframes (opaque `null` origin,
            // e.g. Asset Maid) whose `blob:null/...` URLs cannot be fetched from the main frame.
            WebViewCompat.addWebMessageListener(wv, "pocketrisuDownload", setOf("*")) { view, message, _, _, _ ->
                val currentUrl = view.url ?: return@addWebMessageListener
                if (AppSettings.originOf(Uri.parse(currentUrl)) != origin) return@addWebMessageListener
                val json = try { JSONObject(message.data ?: return@addWebMessageListener) } catch (e: Exception) { return@addWebMessageListener }
                downloads.handle(json)
            }
        } else {
            Log.w(TAG, "WebView too old for WebMessageListener: generation tracking is off")
        }
        val documentStart = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
        if (documentStart) {
            WebViewCompat.addDocumentStartJavaScript(wv, script, setOf(origin))
            WebViewCompat.addDocumentStartJavaScript(wv, subframeDownloadScript, setOf("*"))
        }

        wv.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val url = request.url
                val scheme = url.scheme?.lowercase()
                if (scheme !in setOf("http", "https", "about", "blob", "data", "javascript")) {
                    openOutside(url) // intent:, mailto:, tel:, other apps
                    return true
                }
                // A link the user tapped that leaves the server (and isn't part of
                // the Google login) opens in the browser.
                if (request.isForMainFrame && request.hasGesture() && !isInApp(url, home)) {
                    openOutside(url)
                    return true
                }
                return false
            }

            override fun onPageStarted(view: WebView, url: String?, favicon: android.graphics.Bitmap?) {
                pageLoadFailed = false
                pageLoaded = false
                if (!documentStart && url != null && AppSettings.originOf(Uri.parse(url)) == origin) {
                    view.evaluateJavascript(script, null)
                }
            }

            override fun onPageFinished(view: WebView, url: String?) {
                if (!pageLoadFailed) {
                    pageLoaded = true
                    errorOverlay?.visibility = View.GONE
                    val jobId = pendingOpenJobId
                    if (!jobId.isNullOrEmpty()) {
                        pendingOpenJobId = null
                        openChatInPage(jobId)
                    }
                    val charTarget = pendingOpenChar
                    if (charTarget != null) {
                        pendingOpenChar = null
                        view.postDelayed({
                            if (webView === view) {
                                openCharInPage(charTarget.first, charTarget.second)
                            }
                        }, 300L)
                    }
                }
            }

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (!request.isForMainFrame) return
                val desc = error.description?.toString().orEmpty()
                if (desc.contains("ERR_ABORTED")) return
                pageLoadFailed = true
                showErrorOverlay("$desc (${error.errorCode})")
            }

            // The renderer was killed (memory pressure in the background) or crashed.
            // A server job kept generating; a fresh page picks the answer up again.
            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                Log.w(TAG, "renderer gone (crash=${detail.didCrash()})")
                GenerationTracker.pageWasLost()
                if (view === webView) {
                    webView = null
                    container.removeView(view)
                    view.destroy()
                    showPage()
                } else {
                    view.destroy()
                }
                return true
            }
        }

        wv.webChromeClient = object : WebChromeClient() {
            override fun onCreateWindow(
                view: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message?,
            ): Boolean {
                val transport = resultMsg?.obj as? WebView.WebViewTransport ?: return false
                closePopup()
                val popup = WebView(this@MainActivity).apply {
                    setBackgroundColor(Color.BLACK)
                    settings.javaScriptEnabled = true
                    settings.domStorageEnabled = true
                    settings.javaScriptCanOpenWindowsAutomatically = true
                    ChromeIdentity.apply(settings)
                }
                CookieManager.getInstance().setAcceptThirdPartyCookies(popup, true)

                val cleanup = Handler(Looper.getMainLooper())
                var mounted = false
                var closed = false
                fun finishUnmounted() {
                    if (closed || mounted) return
                    closed = true
                    cleanup.removeCallbacksAndMessages(null)
                    popup.destroy()
                }
                fun mountInAppPopup() {
                    if (mounted || closed) return
                    mounted = true
                    cleanup.removeCallbacksAndMessages(null)
                    showPopupWebView(popup)
                }

                popup.webChromeClient = object : WebChromeClient() {
                    override fun onCloseWindow(window: WebView?) {
                        closed = true
                        cleanup.removeCallbacksAndMessages(null)
                        closePopup()
                    }
                }
                popup.webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(v: WebView, request: WebResourceRequest): Boolean {
                        val url = request.url
                        if (url.toString() == "about:blank") return false
                        val scheme = url.scheme?.lowercase()
                        if (scheme in setOf("http", "https") && isInApp(url, home)) {
                            // Keep window.opener alive for Risu Account / Google OAuth web_message popups.
                            mountInAppPopup()
                            return false
                        }
                        if (scheme == "risuai") {
                            // OAuth callback handled by web_message; ignore custom scheme navigation.
                            return true
                        }
                        openOutside(url)
                        if (mounted) closePopup() else finishUnmounted()
                        return true
                    }

                    override fun onPageStarted(v: WebView, url: String?, favicon: android.graphics.Bitmap?) {
                        val parsed = url?.let { try { Uri.parse(it) } catch (_: Exception) { null } } ?: return
                        if (parsed.scheme in setOf("http", "https") && isInApp(parsed, home)) {
                            mountInAppPopup()
                        }
                    }
                }
                cleanup.postDelayed({ finishUnmounted() }, 8_000)
                transport.webView = popup
                resultMsg.sendToTarget()
                return true
            }

            override fun onShowFileChooser(
                view: WebView, callback: ValueCallback<Array<Uri>>, params: FileChooserParams,
            ): Boolean {
                fileCallback?.onReceiveValue(null)
                fileCallback = callback
                val intent = buildFileChooserIntent(params)
                skipNextLock = true
                return try {
                    pickFiles.launch(intent)
                    true
                } catch (e: ActivityNotFoundException) {
                    try {
                        pickFiles.launch(params.createIntent())
                        true
                    } catch (_: ActivityNotFoundException) {
                        skipNextLock = false
                        fileCallback = null
                        false
                    }
                }
            }

            // Microphone for getUserMedia (voice input), on the app's own server only.
            override fun onPermissionRequest(request: PermissionRequest) {
                if (AppSettings.originOf(request.origin) != origin ||
                    request.resources.any { it != PermissionRequest.RESOURCE_AUDIO_CAPTURE }
                ) {
                    request.deny()
                    return
                }
                if (ContextCompat.checkSelfPermission(this@MainActivity, Manifest.permission.RECORD_AUDIO) ==
                    PackageManager.PERMISSION_GRANTED
                ) {
                    request.grant(request.resources)
                } else {
                    pendingPermission?.deny()
                    pendingPermission = request
                    skipNextLock = true
                    askMicrophone.launch(Manifest.permission.RECORD_AUDIO)
                }
            }
        }

        wv.setDownloadListener { url, userAgent, contentDisposition, mimeType, _ ->
            val parsed = try { Uri.parse(url) } catch (_: Exception) { null }
            val isSameOriginSw = parsed != null &&
                AppSettings.originOf(parsed) == origin &&
                (parsed.path?.startsWith("/sw/") == true)
            if (url.startsWith("blob:") || url.startsWith("data:") || isSameOriginSw) {
                val name = android.webkit.URLUtil.guessFileName(url, contentDisposition, mimeType)
                wv.evaluateJavascript(
                    "window.__pocketRisuSaveBlob && window.__pocketRisuSaveBlob(${JSONObject.quote(url)}, ${JSONObject.quote(name)})",
                    null,
                )
            } else {
                downloads.fromWebView(url, userAgent, contentDisposition, mimeType)
            }
        }

        // Long-press on any image (chat illustration, inlay, or plugin viewer) to save it.
        wv.setOnLongClickListener { view ->
            val hit = (view as? WebView)?.hitTestResult ?: return@setOnLongClickListener false
            if (hit.type != WebView.HitTestResult.IMAGE_TYPE &&
                hit.type != WebView.HitTestResult.SRC_IMAGE_ANCHOR_TYPE
            ) {
                return@setOnLongClickListener false
            }
            val imageUrl = hit.extra?.takeIf { it.isNotBlank() } ?: return@setOnLongClickListener false
            showImageContextMenu(wv, imageUrl, origin)
            true
        }

        applyRendererPriority(GenerationTracker.isRunning, wv)
        return wv
    }

    private fun showImageContextMenu(wv: WebView, imageUrl: String, homeOrigin: String) {
        val isHttp = imageUrl.startsWith("http://", ignoreCase = true) ||
            imageUrl.startsWith("https://", ignoreCase = true)
        val items = if (isHttp) arrayOf("이미지 저장", "이미지 주소 복사") else arrayOf("이미지 저장")
        AlertDialog.Builder(this)
            .setItems(items) { _, which ->
                when (which) {
                    0 -> saveLongPressedImage(wv, imageUrl, homeOrigin)
                    1 -> {
                        val cm = getSystemService(ClipboardManager::class.java)
                        cm?.setPrimaryClip(ClipData.newPlainText("image_url", imageUrl))
                        Toast.makeText(this, "이미지 주소를 복사했어요.", Toast.LENGTH_SHORT).show()
                    }
                }
            }
            .show()
    }

    private fun saveLongPressedImage(wv: WebView, imageUrl: String, homeOrigin: String) {
        val parsed = try { Uri.parse(imageUrl) } catch (_: Exception) { null }
        val sameOrigin = parsed != null && AppSettings.originOf(parsed) == homeOrigin
        if (imageUrl.startsWith("blob:", ignoreCase = true) ||
            imageUrl.startsWith("data:", ignoreCase = true) ||
            sameOrigin
        ) {
            val guessed = if (sameOrigin && parsed?.path?.startsWith("/api/asset/") != true && parsed?.path?.startsWith("/sw/") != true) {
                android.webkit.URLUtil.guessFileName(imageUrl, null, null)
            } else {
                ""
            }
            wv.evaluateJavascript(
                "window.__pocketRisuSaveBlob && window.__pocketRisuSaveBlob(${JSONObject.quote(imageUrl)}, ${JSONObject.quote(guessed)})",
                null,
            )
        } else {
            downloads.fromWebView(imageUrl, wv.settings.userAgentString, null, null)
        }
    }

    /** While a generation runs the renderer stays important even when the app
     *  is not on screen, so the system does not reclaim it first. */
    private fun applyRendererPriority(running: Boolean, wv: WebView? = webView) {
        wv?.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, !running)
    }

    private fun stopJobInPage(jobId: String) {
        webView?.evaluateJavascript(
            "window.__pocketRisuStopGeneration && window.__pocketRisuStopGeneration(${JSONObject.quote(jobId)})",
            null,
        )
    }

    private fun rerollJobInPage(jobId: String) {
        webView?.evaluateJavascript(
            "window.__pocketRisuRerollGeneration && window.__pocketRisuRerollGeneration(${JSONObject.quote(jobId)})",
            null,
        )
    }

    private fun openChatInPage(jobId: String) {
        val wv = webView
        if (wv == null || !pageLoaded) {
            pendingOpenJobId = jobId
            return
        }
        wv.evaluateJavascript(
            "window.__pocketRisuOpenChat && window.__pocketRisuOpenChat(${JSONObject.quote(jobId)})",
            null,
        )
    }

    private fun openCharInPage(chaId: String, chatId: String) {
        val wv = webView
        if (wv == null || !pageLoaded) {
            pendingOpenChar = chaId to chatId
            return
        }
        wv.evaluateJavascript(
            "window.__pocketRisuOpenChar && window.__pocketRisuOpenChar(${JSONObject.quote(chaId)}, ${JSONObject.quote(chatId)})",
            null,
        )
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        val extraJobId = intent.getStringExtra(GenerationTracker.EXTRA_OPEN_JOB_ID)
        if (!extraJobId.isNullOrEmpty()) {
            openChatInPage(extraJobId)
        }
        val extraChaId = intent.getStringExtra(EXTRA_OPEN_CHA_ID)
        if (!extraChaId.isNullOrEmpty()) {
            val extraChatId = intent.getStringExtra(EXTRA_OPEN_CHAT_ID).orEmpty()
            openCharInPage(extraChaId, extraChatId)
            return
        }
        val data = intent.data ?: return
        if (!data.scheme.equals("pocketrisu", ignoreCase = true)) return
        when (data.host?.lowercase()) {
            "open-char" -> {
                val chaId = data.getQueryParameter("chaId")?.trim().orEmpty()
                if (chaId.isNotEmpty()) {
                    val chatId = data.getQueryParameter("chatId")?.trim().orEmpty()
                    openCharInPage(chaId, chatId)
                }
            }
            "open" -> {
                val jobId = data.getQueryParameter("jobId")?.trim().orEmpty()
                if (jobId.isNotEmpty() && extraJobId.isNullOrEmpty()) {
                    openChatInPage(jobId)
                }
            }
            "reroll" -> {
                val jobId = data.getQueryParameter("jobId")?.trim().orEmpty()
                if (jobId.isNotEmpty()) {
                    rerollJobInPage(jobId)
                }
            }
        }
    }

    private fun observeThreeFingerTap(ev: MotionEvent) {
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                threeFingerArmed = false
                threeFingerTriggered = false
                threeFingerFirstDownAt = ev.eventTime
                threeFingerArmedAt = 0L
                threeFingerMaxPointers = 1
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                val count = ev.pointerCount
                if (count > threeFingerMaxPointers) threeFingerMaxPointers = count
                if (count == 3 && !threeFingerArmed && !threeFingerTriggered &&
                    (ev.eventTime - threeFingerFirstDownAt) <= 350L
                ) {
                    threeFingerArmed = true
                    threeFingerArmedAt = ev.eventTime
                    for (i in 0 until 3) {
                        threeFingerIds[i] = ev.getPointerId(i)
                        threeFingerStartX[i] = ev.getX(i)
                        threeFingerStartY[i] = ev.getY(i)
                    }
                } else if (count > 3) {
                    threeFingerArmed = false
                }
            }
            MotionEvent.ACTION_MOVE -> {
                if (threeFingerArmed) {
                    val maxMovePx = 28f * resources.displayMetrics.density
                    for (i in 0 until 3) {
                        val idx = ev.findPointerIndex(threeFingerIds[i])
                        if (idx >= 0) {
                            val dist = hypot(
                                (ev.getX(idx) - threeFingerStartX[i]).toDouble(),
                                (ev.getY(idx) - threeFingerStartY[i]).toDouble(),
                            )
                            if (dist > maxMovePx) {
                                threeFingerArmed = false
                                break
                            }
                        }
                    }
                }
            }
            MotionEvent.ACTION_UP -> {
                if (threeFingerArmed && !threeFingerTriggered &&
                    threeFingerMaxPointers == 3 &&
                    (ev.eventTime - threeFingerArmedAt) <= 450L
                ) {
                    threeFingerTriggered = true
                    threeFingerArmed = false
                    rootFrame.post {
                        if (!isFinishing && !isDestroyed) showQuickUtilityDialog()
                    }
                }
                threeFingerArmed = false
                threeFingerMaxPointers = 0
            }
            MotionEvent.ACTION_CANCEL -> {
                threeFingerArmed = false
                threeFingerMaxPointers = 0
            }
        }
    }

    private fun showQuickUtilityDialog() {
        quickUtilityDialog?.dismiss()
        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()

        val cardBg = GradientDrawable().apply {
            setColor(0xFF161820.toInt())
            cornerRadius = dp(20).toFloat()
            setStroke(dp(1), 0xFF2A2D3A.toInt())
        }
        val sectionBg = GradientDrawable().apply {
            setColor(0xFF1E222E.toInt())
            cornerRadius = dp(12).toFloat()
        }

        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBg
            setPadding(dp(18), dp(18), dp(18), dp(16))
        }

        content.addView(TextView(this).apply {
            text = "PocketRisu 빠른 도구"
            textSize = 17f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(Color.WHITE)
        })
        content.addView(TextView(this).apply {
            text = "3손가락 탭으로 언제든 열 수 있어요"
            textSize = 12f
            setTextColor(0xFF9CA3AF.toInt())
            setPadding(0, dp(2), 0, dp(12))
        })

        // Diagnostics card
        val serverHost = settings?.serverUrl?.let { uri ->
            val h = uri.host.orEmpty()
            if (uri.port != -1) "$h:${uri.port}" else h
        }.takeUnless { it.isNullOrBlank() } ?: "미설정"
        val activeJobs = GenerationTracker.activeJobCount
        val rt = Runtime.getRuntime()
        val jvmMb = ((rt.totalMemory() - rt.freeMemory()) / (1024L * 1024L)).coerceAtLeast(0L)
        val nativeMb = (Debug.getNativeHeapAllocatedSize() / (1024L * 1024L)).coerceAtLeast(0L)
        val pssMb = try {
            val mi = Debug.MemoryInfo()
            Debug.getMemoryInfo(mi)
            mi.totalPss / 1024
        } catch (_: Throwable) {
            -1
        }
        val memText = if (pssMb >= 0) {
            "JVM ${jvmMb}MB · Native ${nativeMb}MB · PSS ${pssMb}MB"
        } else {
            "JVM ${jvmMb}MB · Native ${nativeMb}MB"
        }

        val diagBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = sectionBg
            setPadding(dp(12), dp(10), dp(12), dp(10))
            addView(diagLine("서버", serverHost))
            addView(diagLine("활성 생성", if (activeJobs > 0) "${activeJobs}건 진행 중" else "없음 (0)"))
            addView(diagLine("메모리", memText))
        }
        content.addView(diagBox, LinearLayout.LayoutParams(MATCH, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(14)
        })

        // Live toggles
        content.addView(TextView(this).apply {
            text = "빠른 토글"
            textSize = 12f
            setTextColor(0xFF8B7CF6.toInt())
            setTypeface(typeface, Typeface.BOLD)
            setPadding(0, 0, 0, dp(6))
        })

        val togglesBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                setColor(0xFF1E222E.toInt())
                cornerRadius = dp(12).toFloat()
            }
            setPadding(dp(12), dp(6), dp(12), dp(6))
        }
        togglesBox.addView(
            quickToggleRow("추론 1줄 미리보기", AppSettings.isShowThoughtPreview(this)) { checked ->
                AppSettings.setShowThoughtPreview(this, checked)
                settings = AppSettings.load(this)
            }
        )
        togglesBox.addView(
            quickToggleRow("햅틱 진동", AppSettings.isHapticsEnabled(this)) { checked ->
                AppSettings.setHapticsEnabled(this, checked)
                settings = AppSettings.load(this)
            }
        )
        togglesBox.addView(
            quickToggleRow("Web Audio 강력 유지", AppSettings.isStrongKeepAlive(this)) { checked ->
                AppSettings.setStrongKeepAlive(this, checked)
                settings = AppSettings.load(this)
                webView?.evaluateJavascript(
                    "window.__pocketRisuSetStrongKeepAlive && window.__pocketRisuSetStrongKeepAlive($checked)",
                    null,
                )
            }
        )
        content.addView(togglesBox, LinearLayout.LayoutParams(MATCH, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(14)
        })

        // Quick actions
        content.addView(TextView(this).apply {
            text = "빠른 작업"
            textSize = 12f
            setTextColor(0xFF8B7CF6.toInt())
            setTypeface(typeface, Typeface.BOLD)
            setPadding(0, 0, 0, dp(8))
        })

        var dialogRef: AlertDialog? = null
        val actionsRow = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(quickActionButton("새로고침", dp(8)) {
                dialogRef?.dismiss()
                val wv = webView
                if (wv != null) wv.reload() else showPage()
            })
            addView(quickActionButton("웹 캐시 정리 (로그인 유지)", dp(8)) {
                webView?.clearCache(true)
                Toast.makeText(this@MainActivity, "웹 캐시를 정리했어요. (쿠키·저장소 유지)", Toast.LENGTH_SHORT).show()
                dialogRef?.dismiss()
            })
            addView(quickActionButton("전체 설정 열기", 0) {
                dialogRef?.dismiss()
                openSettingsActivity()
            })
        }
        content.addView(actionsRow, LinearLayout.LayoutParams(MATCH, ViewGroup.LayoutParams.WRAP_CONTENT))

        val closeBtn = Button(this).apply {
            text = "닫기"
            isAllCaps = false
            setTextColor(0xFF9CA3AF.toInt())
            background = GradientDrawable().apply {
                setColor(Color.TRANSPARENT)
                cornerRadius = dp(10).toFloat()
            }
            setOnClickListener { dialogRef?.dismiss() }
        }
        content.addView(closeBtn, LinearLayout.LayoutParams(MATCH, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(8)
        })

        val wrapper = FrameLayout(this).apply {
            setPadding(dp(12), dp(12), dp(12), dp(16))
            addView(ScrollView(this@MainActivity).apply {
                addView(content)
            }, FrameLayout.LayoutParams(MATCH, ViewGroup.LayoutParams.WRAP_CONTENT))
        }

        val dialog = AlertDialog.Builder(this)
            .setView(wrapper)
            .create()
        dialogRef = dialog
        dialog.setOnDismissListener {
            if (quickUtilityDialog === dialog) quickUtilityDialog = null
        }
        dialog.show()
        dialog.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            setGravity(Gravity.BOTTOM)
            setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        }
        quickUtilityDialog = dialog
    }

    private fun diagLine(label: String, value: String): LinearLayout {
        val density = resources.displayMetrics.density
        val padV = (3 * density).toInt()
        return LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, padV, 0, padV)
            addView(TextView(context).apply {
                text = label
                textSize = 12f
                setTextColor(0xFF9CA3AF.toInt())
            }, LinearLayout.LayoutParams((72 * density).toInt(), ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(TextView(context).apply {
                text = value
                textSize = 12f
                setTextColor(0xFFF3F4F6.toInt())
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        }
    }

    private fun quickToggleRow(label: String, initial: Boolean, onChanged: (Boolean) -> Unit): LinearLayout {
        val density = resources.displayMetrics.density
        val padV = (6 * density).toInt()
        val stateBadge = TextView(this).apply {
            text = if (initial) "ON" else "OFF"
            textSize = 11f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(if (initial) 0xFF34D399.toInt() else 0xFF6B7280.toInt())
            setPadding(0, 0, (8 * density).toInt(), 0)
        }
        val sw = Switch(this).apply {
            isChecked = initial
            setOnCheckedChangeListener { _, checked ->
                stateBadge.text = if (checked) "ON" else "OFF"
                stateBadge.setTextColor(if (checked) 0xFF34D399.toInt() else 0xFF6B7280.toInt())
                onChanged(checked)
            }
        }
        return LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, padV, 0, padV)
            addView(TextView(context).apply {
                text = label
                textSize = 14f
                setTextColor(0xFFF3F4F6.toInt())
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            addView(stateBadge)
            addView(sw)
        }
    }

    private fun quickActionButton(label: String, bottomMarginPx: Int, onClick: () -> Unit): Button {
        val density = resources.displayMetrics.density
        val radius = 12f * density
        return Button(this).apply {
            text = label
            textSize = 14f
            isAllCaps = false
            setTextColor(Color.WHITE)
            background = GradientDrawable().apply {
                setColor(0xFF262B3D.toInt())
                cornerRadius = radius
                setStroke((1 * density).toInt(), 0xFF373D54.toInt())
            }
            layoutParams = LinearLayout.LayoutParams(MATCH, (44 * density).toInt()).apply {
                bottomMargin = bottomMarginPx
            }
            setOnClickListener { onClick() }
        }
    }

    private fun showPopupWebView(popup: WebView) {
        closePopup()
        popupWebView = popup
        val density = resources.displayMetrics.density
        val padH = (16 * density).toInt()
        val padV = (10 * density).toInt()
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(0xFF161B26.toInt())
            setPadding(padH, padV, padH, padV)
            addView(TextView(context).apply {
                text = "로그인 / 인증"
                setTextColor(Color.WHITE)
                textSize = 15f
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            addView(Button(context).apply {
                text = "닫기"
                setOnClickListener { closePopup() }
            })
        }
        val wrapper = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.BLACK)
            addView(header, LinearLayout.LayoutParams(MATCH, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(popup, LinearLayout.LayoutParams(MATCH, 0, 1f))
        }
        popupOverlay = wrapper
        val insertIndex = if (lockOverlay != null) rootFrame.indexOfChild(lockOverlay) else rootFrame.childCount
        rootFrame.addView(wrapper, insertIndex, FrameLayout.LayoutParams(MATCH, MATCH))
    }

    private fun closePopup() {
        popupOverlay?.let { rootFrame.removeView(it) }
        popupOverlay = null
        popupWebView?.let {
            it.stopLoading()
            it.destroy()
        }
        popupWebView = null
    }

    private fun destroyWebView() {
        pageLoaded = false
        val wv = webView ?: return
        webView = null
        container.removeView(wv)
        wv.destroy()
    }

    private fun isInApp(url: Uri, home: Uri): Boolean {
        val host = url.host?.lowercase() ?: return true
        if (host == home.host?.lowercase()) return true
        return IN_APP_DOMAINS.any { domain -> host == domain || host.endsWith(".$domain") }
    }

    private fun openOutside(url: Uri) {
        try {
            val intent = if (url.scheme == "intent") {
                Intent.parseUri(url.toString(), Intent.URI_INTENT_SCHEME).apply {
                    addCategory(Intent.CATEGORY_BROWSABLE)
                    component = null
                    selector = null
                }
            } else {
                Intent(Intent.ACTION_VIEW, url)
            }
            startActivity(intent)
        } catch (e: Exception) {
            Log.w(TAG, "no app for $url", e)
        }
    }

    private fun buildFileChooserIntent(params: WebChromeClient.FileChooserParams): Intent {
        val tokens = params.acceptTypes
            .flatMap { it.split(',') }
            .map { it.trim() }
            .filter { it.isNotEmpty() }

        val mimes = LinkedHashSet<String>()
        var allowAny = tokens.isEmpty()
        for (token in tokens) {
            if (token == "*" || token == "*/*") {
                allowAny = true
                break
            } else if (token.startsWith(".")) {
                val ext = token.substring(1).lowercase()
                val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                // Custom extensions like .charx, .risum, .risup have no registered MIME type:
                // open all files so Android's picker does not grey them out.
                if (mime == null) {
                    allowAny = true
                    break
                }
                mimes.add(mime)
            } else if (token.contains('/')) {
                mimes.add(token)
            } else {
                allowAny = true
                break
            }
        }

        return Intent(Intent.ACTION_GET_CONTENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            if (allowAny || mimes.isEmpty()) {
                type = "*/*"
            } else if (mimes.size == 1) {
                type = mimes.first()
            } else {
                type = "*/*"
                putExtra(Intent.EXTRA_MIME_TYPES, mimes.toTypedArray())
            }
            if (params.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE) {
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
        }
    }

    private fun pickedUris(resultCode: Int, data: Intent?): Array<Uri>? {
        if (resultCode != Activity.RESULT_OK || data == null) return null
        val clip = data.clipData
        if (clip != null && clip.itemCount > 0) return Array(clip.itemCount) { clip.getItemAt(it).uri }
        return data.data?.let { arrayOf(it) }
    }

    private fun createErrorOverlay(): LinearLayout {
        val detail = TextView(this).apply {
            setTextColor(Color.LTGRAY)
            gravity = Gravity.CENTER
            setPadding(0, 16, 0, 32)
        }
        errorDetail = detail
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.BLACK)
            setPadding(48, 48, 48, 48)
            visibility = View.GONE
            addView(TextView(context).apply {
                text = "페이지를 불러오지 못했습니다"
                textSize = 18f
                setTextColor(Color.WHITE)
                gravity = Gravity.CENTER
            })
            addView(detail)
            addView(LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER
                addView(Button(context).apply {
                    text = "다시 시도"
                    setOnClickListener {
                        errorOverlay?.visibility = View.GONE
                        val wv = webView
                        val homeUrl = settings?.serverUrl?.toString()
                        if (wv != null) {
                            val current = wv.url
                            if (homeUrl != null && (current.isNullOrEmpty() || (!current.startsWith("http://") && !current.startsWith("https://")))) {
                                wv.loadUrl(homeUrl)
                            } else {
                                wv.reload()
                            }
                        } else {
                            showPage()
                        }
                    }
                })
                addView(Button(context).apply {
                    text = "설정 열기"
                    setOnClickListener { openSettingsActivity() }
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    marginStart = 24
                })
            })
        }
    }

    private fun showErrorOverlay(message: String) {
        errorDetail?.text = message
        errorOverlay?.visibility = View.VISIBLE
    }

    private fun setupView() = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER
        val pad = (24 * resources.displayMetrics.density).toInt()
        setPadding(pad, pad, pad, pad)
        addView(TextView(context).apply {
            text = "PocketRisu / RisuAI 연결"
            textSize = 20f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
        })
        addView(TextView(context).apply {
            text = "PocketRisu 서버 주소 또는 원본 RisuAI(https://risuai.xyz) 주소를 입력하세요.\n(예: https://risu.example.com 또는 http://192.168.0.10:6001)"
            setTextColor(Color.LTGRAY)
            gravity = Gravity.CENTER
            setPadding(0, pad / 2, 0, pad)
        })
        val input = EditText(context).apply {
            setText(AppSettings.rawServer(context))
            hint = "https://risu.example.com 또는 https://risuai.xyz"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            isSingleLine = true
            setTextColor(Color.WHITE)
            setHintTextColor(Color.GRAY)
        }
        addView(input, LinearLayout.LayoutParams(MATCH, ViewGroup.LayoutParams.WRAP_CONTENT))
        addView(Button(context).apply {
            text = "risuai.xyz (원본 RisuAI) 바로 연결"
            isAllCaps = false
            setOnClickListener {
                AppSettings.prefs(context).edit().putString(AppSettings.KEY_SERVER, "https://risuai.xyz").apply()
                showPage()
            }
        }, LinearLayout.LayoutParams(MATCH, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = pad / 2
        })
        addView(LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(0, pad / 2, 0, 0)
            addView(Button(context).apply {
                text = "연결"
                setOnClickListener {
                    val raw = input.text.toString().trim()
                    if (AppSettings.parseServer(raw) == null) {
                        Toast.makeText(context, "올바른 서버 주소를 입력해 주세요.", Toast.LENGTH_SHORT).show()
                        return@setOnClickListener
                    }
                    AppSettings.prefs(context).edit().putString(AppSettings.KEY_SERVER, raw).apply()
                    showPage()
                }
            })
            addView(Button(context).apply {
                text = "설정"
                setOnClickListener { openSettingsActivity() }
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                marginStart = pad / 2
            })
        })
    }
}
