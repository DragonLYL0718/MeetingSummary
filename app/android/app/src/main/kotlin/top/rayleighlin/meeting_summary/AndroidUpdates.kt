package top.rayleighlin.meeting_summary

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

class UpdateApkProvider : FileProvider()

internal class AndroidUpdates(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val packages get() = activity.packageManager

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "currentVersion" -> {
                val current = packages.getPackageInfo(activity.packageName, 0)
                result.success(mapOf("version" to current.versionName, "build" to current.buildNumber()))
            }
            "install" -> Thread {
                val apk = try {
                    verifyUpdate(call)
                } catch (e: SecurityException) {
                    return@Thread result.error("signature", "Incompatible APK signature", null)
                } catch (e: Exception) {
                    return@Thread result.error("invalid", "Invalid update package", null)
                }
                activity.runOnUiThread {
                    try {
                        check(!activity.isFinishing && !activity.isDestroyed)
                        result.success(requestInstall(apk))
                    } catch (e: Exception) {
                        result.error("failed", "Could not open the Android installer", null)
                    }
                }
            }.start()
            else -> result.notImplemented()
        }
    }

    @Suppress("DEPRECATION")
    private fun verifyUpdate(call: MethodCall): File {
        val apk = verifiedApkFile(
            activity.cacheDir,
            requireNotNull(call.argument<String>("path")),
            requireNotNull(call.argument<String>("sha256")),
        )
        val flags = if (Build.VERSION.SDK_INT >= 28) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val current = packages.getPackageInfo(activity.packageName, flags)
        val candidate = requireNotNull(packages.getPackageArchiveInfo(apk.path, flags))
        require(candidate.packageName == current.packageName)
        val signers = current.signers()
        if (signers.isEmpty() || candidate.signers() != signers) {
            throw SecurityException("APK signer mismatch")
        }
        val build = requireNotNull(call.argument<Number>("build")).toLong()
        require(candidate.versionName == requireNotNull(call.argument<String>("version")))
        require(candidate.buildNumber() == build && build > current.buildNumber())
        return apk
    }

    @Suppress("DEPRECATION")
    private fun requestInstall(apk: File): String {
        if (Build.VERSION.SDK_INT >= 26 && !packages.canRequestPackageInstalls()) {
            val uri = Uri.fromParts("package", activity.packageName, null)
            activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, uri))
            return "permission"
        }
        if (Build.VERSION.SDK_INT < 26 &&
            Settings.Secure.getInt(activity.contentResolver, Settings.Secure.INSTALL_NON_MARKET_APPS, 0) == 0
        ) {
            activity.startActivity(Intent(Settings.ACTION_SECURITY_SETTINGS))
            return "permission"
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", apk)
        activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        })
        return "started"
    }

    @Suppress("DEPRECATION")
    private fun PackageInfo.buildNumber() =
        if (Build.VERSION.SDK_INT >= 28) longVersionCode else versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun PackageInfo.signers(): Set<Signature> {
        val certificates = if (Build.VERSION.SDK_INT >= 28) signingInfo?.apkContentsSigners else signatures
        return certificates.orEmpty().toSet()
    }
}

internal fun verifiedApkFile(cache: File, path: String, sha256: String): File {
    val directory = File(cache.canonicalFile, "meeting-summary-updates")
    val apk = File(path).canonicalFile
    require(File(path).isAbsolute && apk.parentFile == directory && apk.extension == "apk" && apk.isFile)
    val digest = MessageDigest.getInstance("SHA-256")
    apk.inputStream().use { input ->
        val buffer = ByteArray(128 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
    }
    require(digest.digest().joinToString("") { "%02x".format(it) } == sha256)
    return apk
}
