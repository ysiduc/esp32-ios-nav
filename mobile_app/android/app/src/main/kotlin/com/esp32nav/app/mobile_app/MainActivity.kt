package com.esp32nav.app.mobile_app

import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val REQ_MEDIA_PROJECTION = 9004

        @Volatile
        private var currentActivity: MainActivity? = null

        fun onNativeWazeStreamStopped(reason: String) {
            val act = currentActivity ?: return
            act.mainHandler.post {
                try {
                    act.androidBridgeChannel?.invokeMethod("onWazeStreamStopped", mapOf("reason" to reason))
                } catch (_: Throwable) {}
            }
        }

        fun onNativeWazeStreamStats(stats: Map<String, Any>) {
            val act = currentActivity ?: return
            act.mainHandler.post {
                try {
                    act.androidBridgeChannel?.invokeMethod("onWazeStreamStats", stats)
                } catch (_: Throwable) {}
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var androidBridgeChannel: MethodChannel? = null
    private var pendingProjectionResult: MethodChannel.Result? = null
    private var pendingProjectionWsUrl: String = "ws://192.168.4.1:8080"
    private var pendingProjectionCropMode: String = "auto"
    private var pendingProjectionQuality: Int = 68
    private var pendingProjectionFps: Int = 11
    private var pendingProjectionTargetPkg: String = "com.waze"

    override fun onResume() {
        super.onResume()
        currentActivity = this
    }

    override fun onDestroy() {
        if (currentActivity === this) currentActivity = null
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        currentActivity = this
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        androidBridgeChannel = MethodChannel(messenger, "com.ysiduc.esp32nav/android_bridge")
        androidBridgeChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "startWazeStream" -> {
                    val args = call.arguments as? Map<*, *>
                    val wsUrl = (args?.get("wsUrl") as? String)?.trim()?.takeIf { it.isNotEmpty() }
                        ?: "ws://192.168.4.1:8080"
                    val cropMode = (args?.get("cropMode") as? String)?.trim()?.takeIf { it.isNotEmpty() }
                        ?: "auto"
                    val jpegQuality = ((args?.get("jpegQuality") as? Number)?.toInt() ?: 68).coerceIn(50, 85)
                    val fps = ((args?.get("fps") as? Number)?.toInt() ?: 11).coerceIn(8, 15)
                    val targetPkg = (args?.get("targetPackage") as? String)?.trim() ?: "com.waze"

                    pendingProjectionResult?.success(mapOf("started" to false, "reason" to "superseded"))
                    pendingProjectionResult = result
                    pendingProjectionWsUrl = wsUrl
                    pendingProjectionCropMode = cropMode
                    pendingProjectionQuality = jpegQuality
                    pendingProjectionFps = fps
                    pendingProjectionTargetPkg = targetPkg

                    try {
                        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                        @Suppress("DEPRECATION")
                        startActivityForResult(mpm.createScreenCaptureIntent(), REQ_MEDIA_PROJECTION)
                    } catch (t: Throwable) {
                        pendingProjectionResult = null
                        result.success(mapOf("started" to false, "reason" to (t.message ?: "projection_intent_failed")))
                    }
                }
                "stopWazeStream" -> {
                    WazeScreenStreamService.stop(this)
                    result.success(true)
                }
                "updateStreamConfig" -> {
                    val args = call.arguments as? Map<*, *>
                    val cropMode = (args?.get("cropMode") as? String)?.trim() ?: "auto"
                    val jpegQuality = ((args?.get("jpegQuality") as? Number)?.toInt() ?: 68).coerceIn(50, 85)
                    val fps = ((args?.get("fps") as? Number)?.toInt() ?: 11).coerceIn(8, 15)
                    WazeScreenStreamService.updateConfig(this, cropMode, jpegQuality, fps)
                    result.success(true)
                }
                "isWazeStreamActive" -> {
                    result.success(WazeScreenStreamService.isRunning)
                }
                "launchPackage" -> {
                    val args = call.arguments as? Map<*, *>
                    val pkg = (args?.get("packageName") as? String)?.trim()?.takeIf { it.isNotEmpty() }
                        ?: "com.waze"
                    result.success(launchExternalPackage(pkg))
                }
                "isNotificationListenerEnabled" -> {
                    result.success(isNotificationServiceEnabled())
                }
                "openNotificationListenerSettings" -> {
                    try {
                        startActivity(
                            Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                        )
                    } catch (_: Throwable) {}
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(messenger, AndroidNotificationBridge.EVENT_CHANNEL_NAME)
            .setStreamHandler(AndroidNotificationBridge.streamHandler)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_MEDIA_PROJECTION) {
            val res = pendingProjectionResult
            pendingProjectionResult = null
            if (res == null) return
            if (resultCode == Activity.RESULT_OK && data != null) {
                WazeScreenStreamService.start(
                    context = this,
                    resultCode = resultCode,
                    data = data,
                    wsUrl = pendingProjectionWsUrl,
                    cropMode = pendingProjectionCropMode,
                    jpegQuality = pendingProjectionQuality,
                    fps = pendingProjectionFps
                )
                val launched = if (pendingProjectionTargetPkg.isNotEmpty()) {
                    launchExternalPackage(pendingProjectionTargetPkg)
                } else false
                res.success(mapOf("started" to true, "launchedApp" to launched))
            } else {
                res.success(mapOf("started" to false, "reason" to "permission_denied"))
            }
        }
    }

    private fun launchExternalPackage(packageName: String): Boolean {
        return try {
            val launchIntent = packageManager.getLaunchIntentForPackage(packageName) ?: return false
            launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(launchIntent)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun isNotificationServiceEnabled(): Boolean {
        val enabled = Settings.Secure.getString(contentResolver, "enabled_notification_listeners") ?: return false
        val expected = ComponentName(this, AndroidNotificationBridge::class.java).flattenToString()
        val shortName = ComponentName(this, AndroidNotificationBridge::class.java).flattenToShortString()
        return enabled.split(":").any {
            it.equals(expected, ignoreCase = true) || it.equals(shortName, ignoreCase = true)
        }
    }
}
