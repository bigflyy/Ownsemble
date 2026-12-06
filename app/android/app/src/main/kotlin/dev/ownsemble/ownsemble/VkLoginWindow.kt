package dev.ownsemble.ownsemble

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Dialog
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.TextView
import android.window.OnBackInvokedDispatcher
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/// The Android side of the channel "ownsemble/vk_login"
/// (lib/vk/vk_login_window.dart; the Windows side is
/// windows/runner/vk_login_window.cpp): VK's own login page in a WebView that
/// fills the screen, with a title bar and a close button.
///
/// Like the private WebView2 window on Windows, it keeps nothing: the
/// WebView's cookies and site data are wiped before the page opens and after
/// it closes, so the session lives only in the app's sealed session folder.
/// If the app is killed while the page is open, or a late request sets
/// cookies after the last wipe, a marker file left by the page makes the
/// next start wipe once.
class VkLoginWindow(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "ownsemble/vk_login")
    private var dialog: Dialog? = null
    private var webView: WebView? = null
    private val handler = Handler(Looper.getMainLooper())

    /// Written when a page opens, removed only by the wipe at a later start.
    private val marker = File(activity.filesDir, "vk-login-page-used")

    init {
        channel.setMethodCallHandler(::handle)
        // Only after a login page was used: loading the WebView costs start
        // time, so it waits until the app is up.
        if (marker.exists()) {
            handler.postDelayed({
                if (!pageInUse) {
                    try {
                        wipe { marker.delete() }
                    } catch (error: Exception) {
                        // No WebView on this system: nothing to wipe.
                    }
                }
            }, START_WIPE_MS)
        }
    }

    /// The activity goes away: the page with it, and the channel stops
    /// answering this object.
    fun dispose() {
        close()
        channel.setMethodCallHandler(null)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "open" -> open(call, result)
            "cookies" -> result.success(if (webView == null) emptyList() else cookies())
            "location" -> result.success(location())
            "capture" -> result.success(capture(call.argument<String>("path") ?: ""))
            "close" -> {
                close()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun open(call: MethodCall, result: MethodChannel.Result) {
        // A second tap on Log in finds the page open, or opening.
        if (webView != null) {
            result.success(true)
            return
        }
        val url = call.argument<String>("url") ?: ""
        val seed = call.argument<List<Map<String, String>>>("cookies") ?: emptyList()
        val agent = call.argument<String>("userAgent")
        val view = try {
            makeWebView(agent)
        } catch (error: Exception) {
            // No WebView provider on this system (disabled or missing).
            result.error("no_webview", null, null)
            return
        }
        webView = view
        pageInUse = true
        try {
            marker.createNewFile()
        } catch (error: Exception) {
            // The next start only skips its wipe; this page still works.
        }
        wipe {
            if (webView !== view) {
                // Closed while the old cookies were being wiped.
                result.error("closed", null, null)
                return@wipe
            }
            seedCookies(seed)
            dialog = makeDialog(view).also { it.show() }
            view.loadUrl(url)
            result.success(true)
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun makeWebView(agent: String?): WebView = WebView(activity).apply {
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        // The browser the app's own VK requests claim to be (vkUserAgent in
        // lib/vk/vk_client.dart): the session is made by and for the
        // desktop web client, as on Windows.
        if (!agent.isNullOrEmpty()) settings.userAgentString = agent
        // The desktop page fits the screen's width and can be zoomed.
        settings.useWideViewPort = true
        settings.loadWithOverviewMode = true
        settings.builtInZoomControls = true
        settings.displayZoomControls = false
        settings.setSupportMultipleWindows(false)
        // Links stay in this page, also those that want a new window.
        webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                request.url.scheme != "https" && request.url.scheme != "http"

            // The page's renderer crashed or was killed: close the page
            // instead of letting Android end the whole app.
            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (webView === view) close() else view.destroy()
                return true
            }
        }
        // The page's console lines stay out of the system log: VK's scripts
        // may print addresses that hold tokens.
        webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(message: ConsoleMessage) = true
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
    }

    private fun makeDialog(view: WebView): Dialog {
        val density = activity.resources.displayMetrics.density
        val title = TextView(activity).apply {
            text = "Log in to VK"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            setTextColor(Color.rgb(0x1f, 0x1f, 0x1f))
            gravity = Gravity.CENTER_VERTICAL
            setPadding((16 * density).toInt(), 0, 0, 0)
        }
        val close = ImageButton(activity).apply {
            setImageResource(android.R.drawable.ic_menu_close_clear_cancel)
            setBackgroundColor(Color.TRANSPARENT)
            contentDescription = "Close"
        }
        val bar = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            setBackgroundColor(Color.WHITE)
            addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f))
            addView(close, LinearLayout.LayoutParams((56 * density).toInt(), ViewGroup.LayoutParams.MATCH_PARENT))
        }
        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.WHITE)
            addView(bar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, (56 * density).toInt()))
            addView(view, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        }
        // The system bars and the keyboard never cover the page.
        root.setOnApplyWindowInsetsListener { v, insets ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.ime())
                v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            } else {
                @Suppress("DEPRECATION")
                v.setPadding(
                    insets.systemWindowInsetLeft, insets.systemWindowInsetTop,
                    insets.systemWindowInsetRight, insets.systemWindowInsetBottom,
                )
            }
            insets
        }
        return Dialog(activity, android.R.style.Theme_DeviceDefault_Light_NoActionBar).apply {
            setContentView(root)
            window?.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
            // Dark status and navigation icons on the white page.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val light = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                    WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
                window?.insetsController?.setSystemBarsAppearance(light, light)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                @Suppress("DEPRECATION")
                window?.decorView?.systemUiVisibility = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
            }
            close.setOnClickListener { dismiss() }
            // Back goes back a page, and closes the window on the first one.
            // Android 16 with target 36 sends Back only to this callback.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                onBackInvokedDispatcher.registerOnBackInvokedCallback(
                    OnBackInvokedDispatcher.PRIORITY_DEFAULT,
                ) { if (view.canGoBack()) view.goBack() else dismiss() }
            }
            setOnKeyListener { _, keyCode, event ->
                if (keyCode != KeyEvent.KEYCODE_BACK) return@setOnKeyListener false
                if (event.action == KeyEvent.ACTION_UP) {
                    if (view.canGoBack()) view.goBack() else dismiss()
                }
                true
            }
            setOnDismissListener { closed(this) }
        }
    }

    /// Closes the page, or stops one still opening. Done when it returns:
    /// the dialog's own dismiss listener runs later and then finds nothing.
    private fun close() {
        val open = dialog
        open?.dismiss()
        if (open != null || webView != null) forget()
    }

    /// Whoever closed it: the close button, Back, the Dart side, a finished login.
    private fun closed(which: Dialog) {
        if (dialog !== which) return
        forget()
    }

    private fun forget() {
        dialog = null
        pageInUse = false
        webView?.let {
            it.stopLoading()
            // Cached VK pages too, not only cookies and storage.
            it.clearCache(true)
            it.destroy()
        }
        webView = null
        wipe {}
        // A request the page sent just before it closed can still set
        // cookies after the wipe (seen at the end of a login: VK's language
        // and visitor cookies), so wipe once more when it has landed, unless
        // a new login page is open by then.
        handler.postDelayed({ if (!pageInUse) wipe {} }, LATE_WIPE_MS)
        channel.invokeMethod("closed", null)
    }

    /// Forgets every cookie and all site data of the app's WebView, on disk
    /// too, then runs [done] on the main thread.
    private fun wipe(done: () -> Unit) {
        WebStorage.getInstance().deleteAllData()
        val cookies = CookieManager.getInstance()
        cookies.removeAllCookies {
            cookies.flush()
            done()
        }
    }

    /// Sets the cookies of the agent's login check before the page loads.
    private fun seedCookies(seed: List<Map<String, String>>) {
        val cookies = CookieManager.getInstance()
        for (cookie in seed) {
            val name = cookie["name"] ?: continue
            val value = cookie["value"] ?: continue
            val domain = cookie["domain"] ?: continue
            val host = domain.removePrefix(".")
            cookies.setCookie("https://$host/", "$name=$value; Domain=$domain; Path=/; Secure")
        }
        cookies.flush()
    }

    /// The cookies the page has for VK's addresses. Android gives each
    /// address's cookies without their domain, so each one gets the host it
    /// was read for; one already found for a parent host is not repeated.
    private fun cookies(): List<Map<String, String>> {
        val manager = CookieManager.getInstance()
        val found = mutableListOf<Map<String, String>>()
        for (address in COOKIE_ADDRESSES) {
            val host = Uri.parse(address).host ?: continue
            val line = manager.getCookie(address) ?: continue
            for (pair in line.split(";")) {
                val at = pair.indexOf('=')
                if (at <= 0) continue
                val name = pair.substring(0, at).trim()
                val value = pair.substring(at + 1).trim()
                val known = found.any {
                    it["name"] == name && it["value"] == value && covers(it["domain"]!!, host)
                }
                if (!known) found.add(mapOf("name" to name, "value" to value, "domain" to host))
            }
        }
        return found
    }

    private fun covers(domain: String, host: String) = host == domain || host.endsWith(".$domain")

    /// Host and path of the page; queries and fragments can hold tokens.
    private fun location(): String {
        val url = webView?.url ?: return ""
        val bare = url.substringBefore('?').substringBefore('#')
        return bare.substringAfter("://", bare)
    }

    /// A PNG of the page at [path]; for the agent's login check.
    private fun capture(path: String): Boolean {
        val view = webView ?: return false
        if (path.isEmpty() || view.width == 0 || view.height == 0) return false
        return try {
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(Canvas(bitmap))
            File(path).outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
            true
        } catch (error: Exception) {
            false
        }
    }

    companion object {
        private const val LATE_WIPE_MS = 3000L
        private const val START_WIPE_MS = 5000L

        /// A login page is open or opening, in any instance: a new activity
        /// gets a new VkLoginWindow, and an old one's late wipe must not clear
        /// the cookies under the new one's page.
        private var pageInUse = false

        /// The addresses whose cookies make up a VK session, as on Windows.
        private val COOKIE_ADDRESSES = listOf(
            "https://vk.ru/",
            "https://login.vk.ru/",
            "https://api.vk.ru/",
            "https://vk.com/",
        )
    }
}
