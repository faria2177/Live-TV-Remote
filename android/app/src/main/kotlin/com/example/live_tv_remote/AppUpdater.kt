package com.example.live_tv_remote

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Native half of the in-app updater (channel "livetv_remote/updater").
 * Dart checks GitHub Releases and downloads the APK into [updateDir];
 * this class only reports the installed version and opens the system
 * package installer. Android itself refuses an APK with a different signature.
 */
class AppUpdater(private val activity: Activity) : MethodChannel.MethodCallHandler {

    private val updateDir: File
        get() = File(activity.cacheDir, "updates").apply { mkdirs() }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "getVersion" -> result.success(versionInfo())
                "getUpdateDir" -> result.success(updateDir.absolutePath)
                "canInstall" -> result.success(canInstall())
                "openInstallPermission" -> result.success(openInstallPermission())
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_ARGUMENT", "APK path missing", null)
                    } else {
                        install(File(path))
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        } catch (error: Throwable) {
            CrashLogStore.append(activity, "UPDATER_ERROR", error.toString())
            result.error("UPDATER_FAILED", error.message ?: error.toString(), null)
        }
    }

    private fun versionInfo(): Map<String, Any> {
        val pm = activity.packageManager
        val info = if (Build.VERSION.SDK_INT >= 33) {
            pm.getPackageInfo(activity.packageName, PackageManager.PackageInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(activity.packageName, 0)
        }
        val code = if (Build.VERSION.SDK_INT >= 28) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
        return mapOf(
            "versionCode" to code,
            "versionName" to (info.versionName ?: ""),
            "packageName" to activity.packageName,
        )
    }

    private fun canInstall(): Boolean =
        Build.VERSION.SDK_INT < 26 || activity.packageManager.canRequestPackageInstalls()

    /** Opens "Install unknown apps" for this app. Returns false if the TV has no such screen. */
    private fun openInstallPermission(): Boolean {
        if (Build.VERSION.SDK_INT < 26) return true
        val specific = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${activity.packageName}")
        )
        val general = Intent(Settings.ACTION_SECURITY_SETTINGS)
        for (intent in listOf(specific, general)) {
            try {
                activity.startActivity(intent)
                return true
            } catch (ignored: ActivityNotFoundException) {
            } catch (ignored: SecurityException) {
            }
        }
        return false
    }

    private fun install(apk: File) {
        val dir = updateDir.canonicalFile
        val file = apk.canonicalFile
        require(file.isFile && file.parentFile == dir) { "APK is not in the update folder" }
        CrashLogStore.append(activity, "UPDATER_INSTALL", "${file.name} ${file.length()} bytes")
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        activity.startActivity(intent)
    }
}
