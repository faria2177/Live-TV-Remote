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

    private val playerProbe = """
        (function(){
          try {
            var v = document.querySelector('video');
            var s = v && (v.currentSrc || v.src);
            if (s && s.indexOf('blob:') !== 0) return s;
            var so = document.querySelector('video source[src]');
            if (so && so.src) return so.src;
            if (window.jwplayer) { var p = jwplayer().getPlaylistItem(); if (p && p.file) return p.file; }
            if (window.videojs && videojs.getPlayers) {
              for (var k in videojs.getPlayers()) { var pl = videojs.getPlayers()[k]; if (pl && pl.currentSrc()) return pl.currentSrc(); }
            }
          } catch (e) {}
          return '';
        })()
    """.trimIndent()

    private fun pollPlayer(view: WebView?, done: AtomicBoolean, finish: (String?) -> Unit, tries: Int) {
        if (view == null || done.get() || tries > 12) return
        view.evaluateJavascript(playerProbe) { raw ->
            val value = raw?.trim()?.removeSurrounding("\"")?.replace("\\/", "/") ?: ""
            if (value.startsWith("http", ignoreCase = true)) {
                finish(value)
            } else {
                main.postDelayed({ pollPlayer(view, done, finish, tries + 1) }, 1000)
            }
        }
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
                        val path = u.substringBefore("?").lowercase()
                        if (path.endsWith(".m3u8") || path.endsWith(".mpd")) finish(u)
                        return null
                    }

                    // Players that load media natively (<video src>, JW Player,
                    // video.js) never request a .m3u8 through the WebView
                    // client: ask the page what it is playing.
                    override fun onPageFinished(view: WebView?, url: String?) {
                        pollPlayer(view, done, ::finish, 0)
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
