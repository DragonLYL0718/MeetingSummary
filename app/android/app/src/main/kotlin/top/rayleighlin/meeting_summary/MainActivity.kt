package top.rayleighlin.meeting_summary

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meeting_summary/updates")
            .setMethodCallHandler(AndroidUpdates(this))
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meeting_summary/model_storage").setMethodCallHandler { call, result ->
            if (call.method == "freeBytes") result.success(cacheDir.usableSpace)
            else result.notImplemented()
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meeting_summary/background").setMethodCallHandler { call, result ->
            val service = Intent(this, RecordingService::class.java)
            try {
                when (call.method) {
                    "start" -> {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
                        }
                        service.putExtra(RecordingService.EXTRA_TITLE, call.argument<String>("title"))
                        service.putExtra(RecordingService.EXTRA_TEXT, call.argument<String>("text"))
                        if (Build.VERSION.SDK_INT >= 26) startForegroundService(service) else startService(service)
                        result.success(null)
                    }
                    "stop" -> {
                        stopService(service)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("failed", e.message, null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meeting_summary/audio_decode").setMethodCallHandler { call, result ->
            if (call.method != "decode") return@setMethodCallHandler result.notImplemented()
            val src = call.argument<String>("src")!!
            val dst = call.argument<String>("dst")!!
            Thread {
                try {
                    AudioDecoder.decode(src, dst)
                    runOnUiThread { result.success(null) }
                } catch (e: Exception) {
                    runOnUiThread { result.error("failed", e.message ?: e.toString(), null) }
                }
            }.start()
        }
    }
}
