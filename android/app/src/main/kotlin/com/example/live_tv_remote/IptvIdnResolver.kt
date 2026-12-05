package com.example.live_tv_remote

import android.annotation.SuppressLint
import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

/**
 * IPTVIDN fallback (channel "livetv_remote/iptvidn"): when the play.php HTML
 * holds no .m3u8, load the page in a hidden WebView and report the FIRST
 * .m3u8 request (the master playlist; later ones can be audio-only tracks).
 * Replies null on timeout, or if the TV firmware has no WebView.
 */
class IptvIdnResolver(private val activity: Activity) : MethodChannel.MethodCallHandler {

    private val main = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "resolveWithWebView") {
            result.notImplemented()
            return
        }
        val url = call.argument<String>("url")
        if (url.isNullOrBlank()) {
            result.error("INVALID_ARGUMENT", "url missing", null)
            return
        }
        val referer = call.argument<String>("referer") ?: "http://iptvidn.com/"
        main.post { resolve(url, referer, result) }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun resolve(url: String, referer: String, result: MethodChannel.Result) {
        val done = AtomicBoolean(false)
        var web: WebView? = null

        fun finish(found: String?) {
            if (!done.compareAndSet(false, true)) return
            main.post {
                try {
                    web?.stopLoading()
                    web?.destroy()
                } catch (ignored: Throwable) {
                }
                web = null
                CrashLogStore.append(activity, "IPTVIDN_WEBVIEW", if (found == null) "not found" else "found")
                result.success(found)
            }
        }

        try {
            web = WebView(activity).apply {
                settings.javaScriptEnabled = true
                settings.domStorageEnabled = true
                settings.mediaPlaybackRequiresUserGesture = false
                CookieManager.getInstance().setAcceptCookie(true)
                webViewClient = object : WebViewClient() {
                    override fun shouldInterceptRequest(
                        view: WebView?,
                        request: WebResourceRequest?
                    ): WebResourceResponse? {
                        val u = request?.url?.toString() ?: return null
                        if (u.substringBefore("?").lowercase().endsWith(".m3u8")) finish(u)
                        return null
                    }
                }
                layout(0, 0, 1280, 720)
                loadUrl(url, mapOf("Referer" to referer))
            }
            main.postDelayed({ finish(null) }, 16_000)
        } catch (error: Throwable) {
            CrashLogStore.append(activity, "IPTVIDN_WEBVIEW_ERROR", error.toString())
            finish(null)
        }
    }
}
