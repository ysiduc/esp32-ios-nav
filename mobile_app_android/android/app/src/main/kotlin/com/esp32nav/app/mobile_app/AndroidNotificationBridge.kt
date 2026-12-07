package com.esp32nav.app.mobile_app

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.flutter.plugin.common.EventChannel

/**
 * NotificationListenerService & EventChannel bridge pushing real-time Android notifications
 * (Zalo, Messenger, Telegram, SMS) and MediaSession playback info to Flutter over
 * EventChannel("com.ysiduc.esp32nav/media_notif_stream") so all 6 ESP32-S3 watchfaces stay live.
 */
class AndroidNotificationBridge : NotificationListenerService() {

    companion object {
        const val EVENT_CHANNEL_NAME = "com.ysiduc.esp32nav/media_notif_stream"

        const val PKG_ZALO = "com.zing.zalo"
        const val PKG_MESSENGER = "com.facebook.orca"
        const val PKG_TELEGRAM = "org.telegram.messenger"

        private val mainHandler = Handler(Looper.getMainLooper())

        @Volatile
        private var eventSink: EventChannel.EventSink? = null

        @Volatile
        var instance: AndroidNotificationBridge? = null

        private var lastMediaSignature: String = ""
        private var lastNotifSignature: String = ""
        private var lastNotifAtMs: Long = 0L

        private val periodicMediaTicker = object : Runnable {
            override fun run() {
                if (eventSink != null) {
                    val media = instance?.readActiveMediaMap() ?: EspNotificationListenerService.getCurrentMediaMap()
                    val isPlaying = (media["isPlaying"] as? Boolean) ?: false
                    val title = (media["title"] as? String) ?: ""
                    if (isPlaying && title.isNotEmpty()) {
                        emitMedia(media)
                    }
                    mainHandler.postDelayed(this, 1000L)
                }
            }
        }

        val streamHandler = object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
                mainHandler.removeCallbacks(periodicMediaTicker)
                mainHandler.post(periodicMediaTicker)
                val initial = instance?.readActiveMediaMap() ?: EspNotificationListenerService.getCurrentMediaMap()
                emitMedia(initial)
            }

            override fun onCancel(arguments: Any?) {
                eventSink = null
                mainHandler.removeCallbacks(periodicMediaTicker)
            }
        }

        fun emitMedia(mediaMap: Map<String, Any>) {
            val payload = HashMap<String, Any>(mediaMap)
            payload["eventType"] = "media"
            mainHandler.post {
                try {
                    eventSink?.success(payload)
                } catch (_: Throwable) {}
            }
        }

        fun emitNotification(appType: String, title: String, text: String, packageName: String = "") {
            if (title.isBlank() && text.isBlank()) return
            val payload = mapOf(
                "eventType" to "notification",
                "app" to appType,
                "packageName" to packageName,
                "title" to title,
                "text" to text
            )
            mainHandler.post {
                try {
                    eventSink?.success(payload)
                } catch (_: Throwable) {}
            }
        }

        fun mapNotificationAppType(pkg: String): String {
            val lower = pkg.lowercase()
            return when {
                lower == PKG_ZALO || lower.contains("zalo") -> "zalo"
                lower == PKG_MESSENGER || lower.contains("facebook.orca") || lower.contains("facebook.mlite") || lower.contains("messenger") -> "messenger"
                lower == PKG_TELEGRAM || lower.contains("telegram") -> "telegram"
                lower.contains("mms") || lower.contains("messaging") || lower.contains("sms") -> "sms"
                else -> "sms"
            }
        }
    }

    private var mediaSessionManager: MediaSessionManager? = null
    private val trackedControllers = mutableListOf<MediaController>()

    private val sessionsListener = MediaSessionManager.OnActiveSessionsChangedListener { controllers ->
        bindControllers(controllers)
    }

    private val controllerCallback = object : MediaController.Callback() {
        override fun onMetadataChanged(metadata: MediaMetadata?) {
            pushMediaUpdate()
        }

        override fun onPlaybackStateChanged(state: PlaybackState?) {
            pushMediaUpdate()
        }
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        instance = this
        setupMediaTracking()
    }

    override fun onListenerDisconnected() {
        clearControllers()
        if (instance === this) instance = null
        super.onListenerDisconnected()
    }

    override fun onDestroy() {
        clearControllers()
        try {
            mediaSessionManager?.removeOnActiveSessionsChangedListener(sessionsListener)
        } catch (_: Throwable) {}
        if (instance === this) instance = null
        super.onDestroy()
    }

    private fun setupMediaTracking() {
        try {
            val mgr = getSystemService(Context.MEDIA_SESSION_SERVICE) as? MediaSessionManager ?: return
            mediaSessionManager = mgr
            val comp = ComponentName(this, AndroidNotificationBridge::class.java)
            mgr.addOnActiveSessionsChangedListener(sessionsListener, comp, mainHandler)
            bindControllers(mgr.getActiveSessions(comp))
        } catch (_: Throwable) {}
    }

    private fun bindControllers(controllers: List<MediaController>?) {
        clearControllers()
        controllers?.forEach { ctrl ->
            try {
                ctrl.registerCallback(controllerCallback, mainHandler)
                trackedControllers.add(ctrl)
            } catch (_: Throwable) {}
        }
        pushMediaUpdate()
    }

    private fun clearControllers() {
        trackedControllers.forEach {
            try {
                it.unregisterCallback(controllerCallback)
            } catch (_: Throwable) {}
        }
        trackedControllers.clear()
    }

    fun readActiveMediaMap(): Map<String, Any> {
        try {
            val mgr = mediaSessionManager
                ?: (getSystemService(Context.MEDIA_SESSION_SERVICE) as? MediaSessionManager)
            val comp = ComponentName(this, AndroidNotificationBridge::class.java)
            val list = mgr?.getActiveSessions(comp) ?: trackedControllers
            val active = list.firstOrNull {
                it.playbackState?.state == PlaybackState.STATE_PLAYING && it.metadata != null
            } ?: list.firstOrNull { it.metadata != null } ?: return emptyMap()

            val meta = active.metadata
            val pb = active.playbackState
            val title = (meta?.getString(MediaMetadata.METADATA_KEY_TITLE)
                ?: meta?.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE)
                ?: "").trim()
            val artist = (meta?.getString(MediaMetadata.METADATA_KEY_ARTIST)
                ?: meta?.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)
                ?: meta?.getString(MediaMetadata.METADATA_KEY_AUTHOR)
                ?: "").trim()
            val durationMs = meta?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0L
            val durationSec = if (durationMs > 0L) (durationMs / 1000L).toInt() else 0
            val isPlaying = pb?.state == PlaybackState.STATE_PLAYING
            var posMs = pb?.position ?: 0L
            if (isPlaying && pb != null && pb.lastPositionUpdateTime > 0L) {
                val delta = SystemClock.elapsedRealtime() - pb.lastPositionUpdateTime
                if (delta > 0L) posMs += (delta * pb.playbackSpeed).toLong()
            }
            val elapsedSec = if (posMs > 0L) (posMs / 1000L).toInt().let {
                if (durationSec > 0) it.coerceAtMost(durationSec) else it
            } else 0

            return mapOf(
                "title" to title,
                "artist" to artist,
                "isPlaying" to isPlaying,
                "duration" to durationSec,
                "elapsedTime" to elapsedSec
            )
        } catch (_: Throwable) {
            return emptyMap()
        }
    }

    private fun pushMediaUpdate() {
        val map = readActiveMediaMap()
        if (map.isEmpty()) return
        val sig = "${map["title"]}|${map["artist"]}|${map["isPlaying"]}|${map["duration"]}"
        if (sig != lastMediaSignature) {
            lastMediaSignature = sig
            emitMedia(map)
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val notif = sbn?.notification ?: return
        val pkg = sbn.packageName ?: return
        if (pkg == applicationContext.packageName || pkg == "android" || pkg == "com.android.systemui") return

        val extras = notif.extras ?: return
        if (extras.containsKey(Notification.EXTRA_MEDIA_SESSION)) {
            pushMediaUpdate()
            return
        }
        val isOngoing = (notif.flags and Notification.FLAG_ONGOING_EVENT) != 0
        val isGroupSummary = (notif.flags and Notification.FLAG_GROUP_SUMMARY) != 0
        if (isOngoing || isGroupSummary) return

        val title = (extras.getCharSequence(Notification.EXTRA_TITLE)
            ?: extras.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE))?.toString()?.trim() ?: ""
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim()
        val text = (if (!bigText.isNullOrEmpty()) bigText else extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim()) ?: ""
        if (title.isEmpty() && text.isEmpty()) return

        val appType = mapNotificationAppType(pkg)
        val now = System.currentTimeMillis()
        val sig = "$appType|$title|$text"
        if (sig == lastNotifSignature && (now - lastNotifAtMs) < 2500L) return
        lastNotifSignature = sig
        lastNotifAtMs = now

        emitNotification(appType, title.ifEmpty { appType.uppercase() }, text.ifEmpty { title }, pkg)
    }
}
