package edu.usf.cam2wzdx

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "edu.usf.cam2wzdx/foreground").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val text = call.argument<String>("text") ?: "Advisory work-zone monitoring"
                    val intent = Intent(this, MonitorService::class.java).putExtra(MonitorService.EXTRA_TEXT, text)
                    startForegroundService(intent)
                    result.success(null)
                }
                "update" -> {
                    val text = call.argument<String>("text") ?: return@setMethodCallHandler result.success(null)
                    val intent = Intent(this, MonitorService::class.java)
                        .setAction(MonitorService.ACTION_UPDATE)
                        .putExtra(MonitorService.EXTRA_TEXT, text)
                    startService(intent)
                    result.success(null)
                }
                "stop" -> {
                    stopService(Intent(this, MonitorService::class.java))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "edu.usf.cam2wzdx/dashcam").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> proxy.start(
                    applicationContext,
                    call.argument<String>("ssid") ?: "",
                    call.argument<String>("password") ?: "",
                    call.argument<String>("allowedHost") ?: "",
                    result,
                )
                "stop" -> {
                    proxy.stop(applicationContext)
                    result.success(null)
                }
                "status" -> result.success(proxy.status(applicationContext))
                else -> result.notImplemented()
            }
        }
    }

    companion object {
        private val proxy = DashcamProxy()
    }
}
