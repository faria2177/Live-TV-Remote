package com.example.live_tv_remote

import android.app.Activity
import android.graphics.Color
import android.net.Uri
import android.util.Base64
import android.view.Gravity
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.drm.DefaultDrmSessionManager
import androidx.media3.exoplayer.drm.FrameworkMediaDrm
import androidx.media3.exoplayer.drm.LocalMediaDrmCallback
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.PlayerView
import org.json.JSONArray
import org.json.JSONObject

/**
 * Fullscreen ClearKey DASH player overlaid on the Flutter activity.
 * License format from the catalog: "kid_hex:key_hex".
 */
@UnstableApi
object ClearKeyPlayer {
    private var player: ExoPlayer? = null
    private var host: FrameLayout? = null

    fun play(
        activity: Activity,
        url: String,
        headers: Map<String, String>,
        license: String,
        onError: (String) -> Unit,
        onReady: () -> Unit,
    ) {
        stop(activity)

        val parts = license.split(":", limit = 2)
        if (parts.size != 2) {
            onError("Invalid ClearKey license")
            return
        }
        val kidHex = parts[0].trim()
        val keyHex = parts[1].trim()
        val keyJson = buildClearKeyJson(kidHex, keyHex)

        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setUserAgent(
                headers["User-Agent"]
                    ?: headers["user-agent"]
                    ?: "Mozilla/5.0 (Linux; Android 11; Android TV) AppleWebKit/537.36"
            )
        if (headers.isNotEmpty()) {
            httpFactory.setDefaultRequestProperties(headers)
        }

        val drmCallback = LocalMediaDrmCallback(keyJson.toByteArray(Charsets.UTF_8))
        val drmSessionManager = DefaultDrmSessionManager.Builder()
            .setUuidAndExoMediaDrmProvider(C.CLEARKEY_UUID, FrameworkMediaDrm.DEFAULT_PROVIDER)
            .build(drmCallback)

        val mediaSourceFactory = DefaultMediaSourceFactory(httpFactory)
            .setDrmSessionManagerProvider { drmSessionManager }

        val exo = ExoPlayer.Builder(activity)
            .setMediaSourceFactory(mediaSourceFactory)
            .build()

        val mediaItem = MediaItem.Builder()
            .setUri(Uri.parse(url))
            .setDrmConfiguration(
                MediaItem.DrmConfiguration.Builder(C.CLEARKEY_UUID).build()
            )
            .build()

        val root = activity.findViewById<ViewGroup>(android.R.id.content)
        val container = FrameLayout(activity).apply {
            setBackgroundColor(Color.BLACK)
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            isClickable = true
            isFocusable = true
        }
        val playerView = PlayerView(activity).apply {
            useController = false
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            )
            player = exo
        }
        container.addView(playerView)
        root.addView(container)

        exo.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY) onReady()
            }

            override fun onPlayerError(error: PlaybackException) {
                onError(error.message ?: "ClearKey playback error")
            }
        })
        exo.setMediaItem(mediaItem)
        exo.prepare()
        exo.playWhenReady = true

        player = exo
        host = container
    }

    fun stop(activity: Activity?) {
        try {
            player?.release()
        } catch (_: Throwable) {
        }
        player = null
        host?.let { view ->
            try {
                (view.parent as? ViewGroup)?.removeView(view)
            } catch (_: Throwable) {
            }
        }
        host = null
    }

    private fun buildClearKeyJson(kidHex: String, keyHex: String): String {
        val kid = hexToBase64Url(kidHex)
        val key = hexToBase64Url(keyHex)
        val keys = JSONArray().put(
            JSONObject()
                .put("kty", "oct")
                .put("kid", kid)
                .put("k", key)
        )
        return JSONObject()
            .put("keys", keys)
            .put("type", "temporary")
            .toString()
    }

    private fun hexToBase64Url(hex: String): String {
        val clean = hex.replace(" ", "").lowercase()
        require(clean.length % 2 == 0) { "hex length" }
        val bytes = ByteArray(clean.length / 2)
        for (i in bytes.indices) {
            bytes[i] = clean.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
        return Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
    }
}
