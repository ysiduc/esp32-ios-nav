package com.esp32nav.app.mobile_app

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.DisplayMetrics
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString.Companion.toByteString
import java.io.ByteArrayOutputStream
import java.net.URI
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * ForegroundService capturing screen via MediaProjection + VirtualDisplay + ImageReader,
 * applying rowStride padding fix, orientation-aware 4:3 smart crop -> 320x240 JPEG,
 * backpressure/throttle (10-12 FPS, >=85ms), and streaming over OkHttp WebSocket to ESP32-S3.
 */
class WazeScreenStreamService : Service() {

    companion object {
        const val CHANNEL_ID = "esp32_waze_stream_channel"
        const val NOTIF_ID = 4210

        const val ACTION_START_STREAM = "com.ysiduc.esp32nav.action.START_WAZE_STREAM"
        const val ACTION_STOP_STREAM = "com.ysiduc.esp32nav.action.STOP_WAZE_STREAM"
        const val ACTION_UPDATE_CONFIG = "com.ysiduc.esp32nav.action.UPDATE_WAZE_CONFIG"

        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val EXTRA_WS_URL = "ws_url"
        const val EXTRA_CROP_MODE = "crop_mode"
        const val EXTRA_JPEG_QUALITY = "jpeg_quality"
        const val EXTRA_FPS = "fps"

        const val TARGET_W = 320
        const val TARGET_H = 240
        const val MAX_ESP32_JPEG_BYTES = 32000

        @Volatile
        var isRunning: Boolean = false
            private set

        fun start(
            context: Context,
            resultCode: Int,
            data: Intent,
            wsUrl: String,
            cropMode: String,
            jpegQuality: Int,
            fps: Int
        ) {
            val intent = Intent(context, WazeScreenStreamService::class.java).apply {
                action = ACTION_START_STREAM
                putExtra(EXTRA_RESULT_CODE, resultCode)
                putExtra(EXTRA_RESULT_DATA, data)
                putExtra(EXTRA_WS_URL, wsUrl)
                putExtra(EXTRA_CROP_MODE, cropMode)
                putExtra(EXTRA_JPEG_QUALITY, jpegQuality)
                putExtra(EXTRA_FPS, fps)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun updateConfig(context: Context, cropMode: String, jpegQuality: Int, fps: Int) {
            if (!isRunning) return
            val intent = Intent(context, WazeScreenStreamService::class.java).apply {
                action = ACTION_UPDATE_CONFIG
                putExtra(EXTRA_CROP_MODE, cropMode)
                putExtra(EXTRA_JPEG_QUALITY, jpegQuality)
                putExtra(EXTRA_FPS, fps)
            }
            try {
                context.startService(intent)
            } catch (_: Throwable) {}
        }

        fun stop(context: Context) {
            try {
                val intent = Intent(context, WazeScreenStreamService::class.java).apply {
                    action = ACTION_STOP_STREAM
                }
                context.startService(intent)
            } catch (_: Throwable) {
                try {
                    context.stopService(Intent(context, WazeScreenStreamService::class.java))
                } catch (_: Throwable) {}
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var captureThread: HandlerThread? = null
    private var captureHandler: Handler? = null

    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var displayManager: DisplayManager? = null
    private var wakeLock: PowerManager.WakeLock? = null

    private var wsUrl: String = "ws://192.168.4.1:8080"
    @Volatile
    private var cropMode: String = "auto" // "auto", "portrait", "landscape"
    @Volatile
    private var jpegQuality: Int = 68
    @Volatile
    private var targetFps: Int = 11

    private var captureWidth: Int = 720
    private var captureHeight: Int = 1280
    private var captureDensityDpi: Int = DisplayMetrics.DENSITY_DEFAULT

    private val isSending = AtomicBoolean(false)
    private val isStopping = AtomicBoolean(false)
    @Volatile
    private var lastFrameCaptureMs: Long = 0L
    @Volatile
    private var lastSendStartMs: Long = 0L

    private var okHttpClient: OkHttpClient? = null
    private var webSocket: WebSocket? = null
    @Volatile
    private var wsConnected: Boolean = false
    @Volatile
    private var lastReconnectAttemptMs: Long = 0L

    private val scaledBitmap: Bitmap = Bitmap.createBitmap(TARGET_W, TARGET_H, Bitmap.Config.ARGB_8888)
    private val scaledCanvas: Canvas = Canvas(scaledBitmap)
    private val scalePaint: Paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.DITHER_FLAG)
    private val jpegOut = ByteArrayOutputStream(24576)

    private var fpsWindowStartMs: Long = 0L
    private var fpsFrameCounter: Int = 0
    @Volatile
    private var measuredFps: Double = 0.0
    @Volatile
    private var lastFrameKb: Int = 0

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {}
        override fun onDisplayRemoved(displayId: Int) {}
        override fun onDisplayChanged(displayId: Int) {
            if (!isRunning || isStopping.get()) return
            checkAndHandleRotationResize()
        }
    }

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            if (isStopping.compareAndSet(false, true)) {
                cleanupAndStop("projection_stopped")
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        displayManager = getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
        try {
            displayManager?.registerDisplayListener(displayListener, mainHandler)
        } catch (_: Throwable) {}
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP_STREAM -> {
                if (isStopping.compareAndSet(false, true)) {
                    cleanupAndStop("user_stopped")
                }
                return START_NOT_STICKY
            }
            ACTION_UPDATE_CONFIG -> {
                cropMode = intent.getStringExtra(EXTRA_CROP_MODE) ?: cropMode
                jpegQuality = intent.getIntExtra(EXTRA_JPEG_QUALITY, jpegQuality).coerceIn(50, 85)
                targetFps = intent.getIntExtra(EXTRA_FPS, targetFps).coerceIn(8, 15)
                return START_STICKY
            }
            ACTION_START_STREAM -> {
                val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
                @Suppress("DEPRECATION")
                val resultData: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
                } else {
                    intent.getParcelableExtra(EXTRA_RESULT_DATA)
                }

                wsUrl = intent.getStringExtra(EXTRA_WS_URL)?.takeIf { it.isNotBlank() }
                    ?: "ws://192.168.4.1:8080"
                cropMode = intent.getStringExtra(EXTRA_CROP_MODE) ?: "auto"
                jpegQuality = intent.getIntExtra(EXTRA_JPEG_QUALITY, 68).coerceIn(50, 85)
                targetFps = intent.getIntExtra(EXTRA_FPS, 11).coerceIn(8, 15)

                // CRITICAL for Android 14/15: startForeground MUST be called BEFORE getMediaProjection!
                ensureNotificationChannel()
                val notification = buildNotification()
                try {
                    ServiceCompat.startForeground(
                        this,
                        NOTIF_ID,
                        notification,
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
                        } else {
                            0
                        }
                    )
                } catch (_: Throwable) {
                    try {
                        startForeground(NOTIF_ID, notification)
                    } catch (_: Throwable) {
                        stopSelf()
                        return START_NOT_STICKY
                    }
                }

                if (resultCode != Activity.RESULT_OK || resultData == null) {
                    cleanupAndStop("invalid_projection_token")
                    return START_NOT_STICKY
                }

                startCapturePipeline(resultCode, resultData)
                return START_STICKY
            }
            else -> return START_NOT_STICKY
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (isRunning && !isStopping.get()) {
            checkAndHandleRotationResize()
        }
    }

    override fun onDestroy() {
        try {
            displayManager?.unregisterDisplayListener(displayListener)
        } catch (_: Throwable) {}
        if (isStopping.compareAndSet(false, true)) {
            cleanupResources()
        }
        isRunning = false
        super.onDestroy()
    }

    private fun startCapturePipeline(resultCode: Int, resultData: Intent) {
        cleanupResources()
        isStopping.set(false)
        isSending.set(false)
        lastFrameCaptureMs = 0L
        fpsWindowStartMs = SystemClock.elapsedRealtime()
        fpsFrameCounter = 0

        acquireWakeLock()
        ensureCaptureThread()

        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        if (mpm == null) {
            cleanupAndStop("no_projection_service")
            return
        }

        val projection = try {
            mpm.getMediaProjection(resultCode, resultData)
        } catch (_: Throwable) {
            null
        }
        if (projection == null) {
            cleanupAndStop("get_projection_failed")
            return
        }
        mediaProjection = projection

        // CRITICAL for Android 14+: registerCallback MUST be called BEFORE createVirtualDisplay!
        projection.registerCallback(projectionCallback, captureHandler)

        updateDisplayDimensions()
        createImageReaderAndVirtualDisplay(projection)
        connectWebSocket()

        isRunning = true
        MainActivity.onNativeWazeStreamStats(
            mapOf(
                "running" to true,
                "wsConnected" to wsConnected,
                "wsUrl" to wsUrl,
                "fps" to measuredFps,
                "frameKb" to lastFrameKb
            )
        )
    }

    private fun ensureCaptureThread() {
        if (captureThread == null || captureThread?.isAlive != true) {
            captureThread = HandlerThread("WazeScreenCapture").apply { start() }
            captureHandler = Handler(captureThread!!.looper)
        }
    }

    private fun updateDisplayDimensions() {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        var rawW = 1080
        var rawH = 1920
        var dpi = resources.displayMetrics.densityDpi

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            rawW = bounds.width().coerceAtLeast(320)
            rawH = bounds.height().coerceAtLeast(320)
        } else {
            @Suppress("DEPRECATION")
            val dm = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(dm)
            rawW = dm.widthPixels.coerceAtLeast(320)
            rawH = dm.heightPixels.coerceAtLeast(320)
            dpi = dm.densityDpi
        }

        // Downscale capture resolution proportionally so short side <= 720px for fast JPEG pipeline
        val shortSide = minOf(rawW, rawH)
        val scale = if (shortSide > 720) 720f / shortSide.toFloat() else 1f
        captureWidth = ((rawW * scale).toInt() and 0xFFFE).coerceAtLeast(320)
        captureHeight = ((rawH * scale).toInt() and 0xFFFE).coerceAtLeast(240)
        captureDensityDpi = ((dpi * scale).toInt()).coerceAtLeast(120)
    }

    private fun createImageReaderAndVirtualDisplay(projection: MediaProjection) {
        imageReader?.close()
        val reader = ImageReader.newInstance(captureWidth, captureHeight, PixelFormat.RGBA_8888, 2)
        reader.setOnImageAvailableListener({ r ->
            onFrameAvailable(r)
        }, captureHandler)
        imageReader = reader

        virtualDisplay?.release()
        virtualDisplay = projection.createVirtualDisplay(
            "WazeEsp32StreamDisplay",
            captureWidth,
            captureHeight,
            captureDensityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            reader.surface,
            null,
            captureHandler
        )
    }

    private fun checkAndHandleRotationResize() {
        val prevW = captureWidth
        val prevH = captureHeight
        updateDisplayDimensions()
        if (captureWidth == prevW && captureHeight == prevH) return

        val handler = captureHandler ?: return
        handler.post {
            if (!isRunning || isStopping.get()) return@post
            try {
                imageReader?.close()
                val reader = ImageReader.newInstance(captureWidth, captureHeight, PixelFormat.RGBA_8888, 2)
                reader.setOnImageAvailableListener({ r ->
                    onFrameAvailable(r)
                }, captureHandler)
                imageReader = reader
                virtualDisplay?.resize(captureWidth, captureHeight, captureDensityDpi)
                virtualDisplay?.surface = reader.surface
            } catch (_: Throwable) {}
        }
    }

    private fun onFrameAvailable(reader: ImageReader) {
        val image: Image? = try {
            reader.acquireLatestImage()
        } catch (_: Throwable) {
            null
        }
        if (image == null) return

        try {
            if (!isRunning || isStopping.get()) return

            val now = SystemClock.elapsedRealtime()
            val minIntervalMs = (1000L / targetFps.coerceIn(8, 15)).coerceAtLeast(85L)

            // Safety valve: release backpressure if ESP32 ACK didn't arrive within 350ms
            if (isSending.get() && (now - lastSendStartMs) > 350L) {
                isSending.set(false)
            }

            if (now - lastFrameCaptureMs < minIntervalMs) {
                return
            }
            if (!wsConnected) {
                if (now - lastReconnectAttemptMs > 2000L) {
                    lastReconnectAttemptMs = now
                    connectWebSocket()
                }
                return
            }
            if (!isSending.compareAndSet(false, true)) {
                return
            }

            lastFrameCaptureMs = now
            lastSendStartMs = now

            val jpegBytes = convertImageToEsp32Jpeg(image)
            if (jpegBytes == null || jpegBytes.isEmpty()) {
                isSending.set(false)
                return
            }

            val ws = webSocket
            if (ws == null || !wsConnected) {
                isSending.set(false)
                return
            }

            val ok = ws.send(jpegBytes.toByteString(0, jpegBytes.size))
            if (!ok) {
                isSending.set(false)
                return
            }

            lastFrameKb = (jpegBytes.size + 512) / 1024
            fpsFrameCounter++
            val windowElapsed = now - fpsWindowStartMs
            if (windowElapsed >= 1000L) {
                measuredFps = (fpsFrameCounter * 1000.0) / windowElapsed.toDouble()
                fpsFrameCounter = 0
                fpsWindowStartMs = now
                MainActivity.onNativeWazeStreamStats(
                    mapOf(
                        "running" to true,
                        "wsConnected" to wsConnected,
                        "wsUrl" to wsUrl,
                        "fps" to ((measuredFps * 10.0).toInt() / 10.0),
                        "frameKb" to lastFrameKb
                    )
                )
            }
        } catch (_: Throwable) {
            isSending.set(false)
        } finally {
            try {
                image.close()
            } catch (_: Throwable) {}
        }
    }

    private fun convertImageToEsp32Jpeg(image: Image): ByteArray? {
        val planes = image.planes
        if (planes.isEmpty()) return null
        val plane = planes[0]
        val buffer = plane.buffer ?: return null
        val imgW = image.width
        val imgH = image.height
        if (imgW <= 0 || imgH <= 0) return null

        val pixelStride = plane.pixelStride
        val rowStride = plane.rowStride
        val rowPadding = rowStride - pixelStride * imgW
        val paddedWidth = if (pixelStride > 0 && rowPadding > 0) {
            imgW + rowPadding / pixelStride
        } else {
            imgW
        }

        var rawBitmap: Bitmap? = null
        var cleanBitmap: Bitmap? = null
        return try {
            buffer.rewind()
            rawBitmap = Bitmap.createBitmap(paddedWidth, imgH, Bitmap.Config.ARGB_8888)
            rawBitmap.copyPixelsFromBuffer(buffer)

            cleanBitmap = if (paddedWidth != imgW) {
                Bitmap.createBitmap(rawBitmap, 0, 0, imgW, imgH).also {
                    rawBitmap.recycle()
                    rawBitmap = null
                }
            } else {
                rawBitmap.also { rawBitmap = null }
            }

            val srcRect = computeSmart43CropRect(imgW, imgH, cropMode)
            val dstRect = Rect(0, 0, TARGET_W, TARGET_H)
            scaledCanvas.drawBitmap(cleanBitmap!!, srcRect, dstRect, scalePaint)

            var q = jpegQuality.coerceIn(50, 85)
            jpegOut.reset()
            scaledBitmap.compress(Bitmap.CompressFormat.JPEG, q, jpegOut)
            while (jpegOut.size() > MAX_ESP32_JPEG_BYTES && q > 36) {
                q -= 12
                jpegOut.reset()
                scaledBitmap.compress(Bitmap.CompressFormat.JPEG, q.coerceAtLeast(36), jpegOut)
            }
            jpegOut.toByteArray()
        } catch (_: Throwable) {
            null
        } finally {
            try { rawBitmap?.recycle() } catch (_: Throwable) {}
            try { cleanBitmap?.recycle() } catch (_: Throwable) {}
        }
    }

    private fun computeSmart43CropRect(imgW: Int, imgH: Int, mode: String): Rect {
        val isLandscape = imgW > imgH
        val useLandscapeCrop = when (mode) {
            "landscape" -> true
            "portrait" -> false
            else -> isLandscape
        }

        if (useLandscapeCrop) {
            // Center-crop largest 4:3 rectangle
            var cropH = imgH
            var cropW = (cropH * 4) / 3
            if (cropW > imgW) {
                cropW = imgW
                cropH = (cropW * 3) / 4
            }
            val left = ((imgW - cropW) / 2).coerceAtLeast(0)
            val top = ((imgH - cropH) / 2).coerceAtLeast(0)
            return Rect(left, top, (left + cropW).coerceAtMost(imgW), (top + cropH).coerceAtMost(imgH))
        } else {
            // Portrait Waze crop: start at top=12% height with 4:3 aspect ratio
            var cropW = imgW
            var cropH = (cropW * 3) / 4
            var top = (imgH * 0.12f).toInt().coerceAtLeast(0)
            if (top + cropH > imgH) {
                if (cropH <= imgH) {
                    top = imgH - cropH
                } else {
                    cropH = (imgH - top).coerceAtLeast(1)
                    cropW = ((cropH * 4) / 3).coerceAtMost(imgW)
                }
            }
            val left = ((imgW - cropW) / 2).coerceAtLeast(0)
            return Rect(left, top, (left + cropW).coerceAtMost(imgW), (top + cropH).coerceAtMost(imgH))
        }
    }

    private fun connectWebSocket() {
        try {
            webSocket?.cancel()
            webSocket = null
        } catch (_: Throwable) {}
        wsConnected = false

        val targetHost = try {
            URI(wsUrl).host ?: "192.168.4.1"
        } catch (_: Throwable) {
            "192.168.4.1"
        }

        val builder = OkHttpClient.Builder()
            .connectTimeout(1500, TimeUnit.MILLISECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .writeTimeout(1500, TimeUnit.MILLISECONDS)
            .retryOnConnectionFailure(true)

        // Bind socket to ESP32 Wi-Fi network so Mobile Data (4G/5G for Waze) never hijacks routing
        findEspWifiNetwork(targetHost)?.let { wifiNet ->
            builder.socketFactory(wifiNet.socketFactory)
        }

        val client = builder.build()
        okHttpClient = client

        val request = Request.Builder().url(wsUrl).build()
        webSocket = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                wsConnected = true
                isSending.set(false)
                // Ensure ESP32 is in active navigation screen (nav=1)
                try {
                    webSocket.send("{\"nav\":1}")
                } catch (_: Throwable) {}
                MainActivity.onNativeWazeStreamStats(
                    mapOf(
                        "running" to true,
                        "wsConnected" to true,
                        "wsUrl" to wsUrl,
                        "fps" to measuredFps,
                        "frameKb" to lastFrameKb
                    )
                )
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text.contains("K") || text.contains("ACK")) {
                    isSending.set(false)
                }
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                wsConnected = false
                isSending.set(false)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                wsConnected = false
                isSending.set(false)
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                wsConnected = false
                isSending.set(false)
                MainActivity.onNativeWazeStreamStats(
                    mapOf(
                        "running" to isRunning,
                        "wsConnected" to false,
                        "wsUrl" to wsUrl,
                        "fps" to 0.0,
                        "frameKb" to lastFrameKb
                    )
                )
            }
        })
    }

    @Suppress("DEPRECATION")
    private fun findEspWifiNetwork(targetHost: String): Network? {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return null
            val candidates = mutableListOf<Pair<Int, Network>>()
            for (net in cm.allNetworks) {
                val caps = cm.getNetworkCapabilities(net) ?: continue
                if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) continue
                val lp = cm.getLinkProperties(net)
                val hostPrefix = targetHost.substringBeforeLast('.', "192.168.4")
                val matchesSubnet = lp?.linkAddresses?.any {
                    val addr = it.address.hostAddress ?: ""
                    addr.startsWith("192.168.4.") || addr.startsWith("$hostPrefix.")
                } == true || lp?.dhcpServerAddress?.hostAddress == targetHost
                candidates.add((if (matchesSubnet) 0 else 1) to net)
            }
            candidates.sortBy { it.first }
            candidates.firstOrNull()?.second
        } catch (_: Throwable) {
            null
        }
    }

    private fun cleanupAndStop(reason: String) {
        cleanupResources()
        isRunning = false
        try {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {}
        MainActivity.onNativeWazeStreamStopped(reason)
        stopSelf()
    }

    private fun cleanupResources() {
        isSending.set(false)
        wsConnected = false
        try {
            webSocket?.send("{\"nav\":0}")
            webSocket?.close(1000, "Stopped")
        } catch (_: Throwable) {}
        webSocket = null
        try {
            okHttpClient?.dispatcher?.executorService?.shutdown()
        } catch (_: Throwable) {}
        okHttpClient = null

        try {
            virtualDisplay?.release()
        } catch (_: Throwable) {}
        virtualDisplay = null

        try {
            imageReader?.close()
        } catch (_: Throwable) {}
        imageReader = null

        try {
            mediaProjection?.unregisterCallback(projectionCallback)
            mediaProjection?.stop()
        } catch (_: Throwable) {}
        mediaProjection = null

        try {
            captureThread?.quitSafely()
        } catch (_: Throwable) {}
        captureThread = null
        captureHandler = null

        releaseWakeLock()
    }

    private fun acquireWakeLock() {
        try {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "esp32nav:waze_stream_wake")
                wakeLock?.setReferenceCounted(false)
            }
            if (wakeLock?.isHeld != true) {
                wakeLock?.acquire(4 * 60 * 60 * 1000L)
            }
        } catch (_: Throwable) {}
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Throwable) {}
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val ch = NotificationChannel(
            CHANNEL_ID,
            "Stream màn hình Waze sang ESP32-S3",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Hiển thị khi đang stream Waze/WazeMod sang màn hình ESP32-S3"
            setShowBadge(false)
        }
        nm.createNotificationChannel(ch)
    }

    private fun buildNotification(): Notification {
        val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }

        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPendingIntent = PendingIntent.getActivity(this, 0, openAppIntent, piFlags)

        val stopIntent = Intent(this, WazeScreenStreamService::class.java).apply {
            action = ACTION_STOP_STREAM
        }
        val stopPendingIntent = PendingIntent.getService(this, 1, stopIntent, piFlags)

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Đang stream Waze → ESP32-S3")
            .setContentText("Khung hình 320×240 đang phát qua Wi-Fi")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setContentIntent(openPendingIntent)
            .addAction(0, "Dừng Stream", stopPendingIntent)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }
}
