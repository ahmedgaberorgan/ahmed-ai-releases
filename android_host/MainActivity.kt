package com.ahmedgaber.ai_app

import android.Manifest
import android.app.*
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.*
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import kotlin.math.max

class MainActivity : FlutterActivity() {
    private var pending: MethodChannel.Result? = null
    private var shared: Map<String, Any?>? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val jpegExecutor = Executors.newSingleThreadExecutor()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        showOverLock(intent)
        if (savedInstanceState == null) capture(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        showOverLock(intent)
        capture(intent)
    }

    // التطبيق يظهر فوق قفل الشاشة بس لما يكون جاي من إشعار المكالمة، عشان المحادثات ما تبانش
    private fun showOverLock(intent: Intent?) {
        if (Build.VERSION.SDK_INT < 27) return
        val payload = intent?.getStringExtra("payload")
        val call = intent?.action == "SELECT_NOTIFICATION" &&
            (payload == "BRIEF" || payload?.startsWith("CALL:") == true || payload?.startsWith("WAKE:") == true) &&
            intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0
        setShowWhenLocked(call)
        setTurnScreenOn(call)
    }

    override fun onStop() {
        super.onStop()
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(false)
            setTurnScreenOn(false)
        }
    }

    override fun onDestroy() {
        pending?.success(false)
        pending = null
        jpegExecutor.shutdownNow()
        super.onDestroy()
    }

    // اللي جاي من زرار "مشاركة" في تطبيق تاني
    private fun capture(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        val uri: Uri? = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        }
        shared = try {
            when {
                // content بس: رابط file ممكن يشاور على ملفات التطبيق نفسه
                uri != null && uri.scheme == "content" -> mapOf(
                    "text" to text,
                    "mime" to (contentResolver.getType(uri) ?: intent.type),
                    "name" to fileName(uri),
                    "bytes" to read(uri))
                text != null -> mapOf("text" to text)
                else -> null
            }
        } catch (e: Exception) {
            mapOf("error" to "مقدرتش أقرا الملف، أو حجمه أكبر من 8 ميجا")
        }
    }

    private fun fileName(uri: Uri): String {
        val raw = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: uri.lastPathSegment ?: "file.txt"
        return raw.replace('\\', '/').substringAfterLast('/').ifEmpty { "file.txt" }
    }

    private fun read(uri: Uri): ByteArray {
        val out = ByteArrayOutputStream()
        val input = contentResolver.openInputStream(uri) ?: error("cannot open stream")
        input.use { stream ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val n = stream.read(buffer)
                if (n < 0) break
                out.write(buffer, 0, n)
                require(out.size() <= 8 * 1024 * 1024)
            }
        }
        return out.toByteArray()
    }

    private fun encodeJpeg(nv21: ByteArray, w: Int, h: Int, rotation: Int): ByteArray? {
        val raw = ByteArrayOutputStream()
        YuvImage(nv21, ImageFormat.NV21, w, h, null)
            .compressToJpeg(Rect(0, 0, w, h), 70, raw)
        val bytes = raw.toByteArray()
        val maxSide = max(w, h)
        if (rotation == 0 && maxSide <= 720) return bytes

        val full = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
        var transformed: Bitmap? = null
        return try {
            val matrix = Matrix()
            if (maxSide > 720) {
                val scale = 720f / maxSide.toFloat()
                matrix.postScale(scale, scale)
            }
            if (rotation != 0) {
                matrix.postRotate(rotation.toFloat())
            }
            transformed = Bitmap.createBitmap(full, 0, 0, full.width, full.height, matrix, true)
            val out = ByteArrayOutputStream()
            transformed.compress(Bitmap.CompressFormat.JPEG, 70, out)
            out.toByteArray()
        } finally {
            if (transformed != null && transformed !== full) transformed.recycle()
            full.recycle()
        }
    }

    private fun getVibrator(): Vibrator? = try {
        if (Build.VERSION.SDK_INT >= 31) {
            getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(VIBRATOR_SERVICE) as? Vibrator
        }
    } catch (_: Exception) {
        null
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "share").setMethodCallHandler { call, result ->
            if (call.method == "take") {
                result.success(shared)
                shared = null
            } else result.notImplemented()
        }
        // البطارية والحرارة والهزاز لوضع المشي
        MethodChannel(engine.dartExecutor.binaryMessenger, "device").setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> {
                    val battery = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                    val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
                    val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
                    if (level < 0 || scale <= 0) result.success(null)
                    else result.success(mapOf(
                        "battery" to level * 100 / scale,
                        "temperature" to (battery?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0),
                        "charging" to ((battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0),
                        "thermal" to (if (Build.VERSION.SDK_INT >= 29)
                            getSystemService(PowerManager::class.java)?.currentThermalStatus ?: 0 else 0)))
                }
                "vibrate" -> {
                    val rawPattern = call.argument<List<Int>>("pattern")
                    if (rawPattern.isNullOrEmpty() || rawPattern.size > 20) {
                        result.error("INVALID_ARGS", "pattern invalid", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val pattern = rawPattern.map { it.coerceIn(0, 5000).toLong() }.toLongArray()
                        val vibrator = getVibrator()
                        if (vibrator != null && vibrator.hasVibrator()) {
                            if (Build.VERSION.SDK_INT >= 26) {
                                vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1))
                            } else {
                                @Suppress("DEPRECATION")
                                vibrator.vibrate(pattern, -1)
                            }
                        }
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("VIBRATE_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "screen").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    pending?.success(false)
                    pending = result
                    try {
                        val manager = getSystemService(MediaProjectionManager::class.java)
                        if (manager == null) {
                            pending?.success(false)
                            pending = null
                        } else {
                            startActivityForResult(manager.createScreenCaptureIntent(), 77)
                        }
                    } catch (e: Exception) {
                        pending?.success(false)
                        pending = null
                    }
                }
                "jpeg" -> {
                    val w = call.argument<Int>("w") ?: 0
                    val h = call.argument<Int>("h") ?: 0
                    val rawRotation = call.argument<Int>("rotation") ?: 0
                    val rotation = ((rawRotation % 360) + 360) % 360
                    val nv21 = call.argument<ByteArray>("bytes")
                    val minBytes = w.toLong() * h.toLong() + w.toLong() * (h / 2).toLong()
                    if (w <= 0 || h <= 0 || w > 4096 || h > 4096 || nv21 == null ||
                        nv21.size.toLong() < minBytes || rotation !in listOf(0, 90, 180, 270)) {
                        result.error("INVALID_ARGS", "invalid frame", null)
                        return@setMethodCallHandler
                    }
                    if (jpegExecutor.isShutdown) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    jpegExecutor.execute {
                        try {
                            val encoded = encodeJpeg(nv21, w, h, rotation)
                            mainHandler.post { result.success(encoded) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("JPEG_ERROR", e.message, null) }
                        }
                    }
                }
                "frame" -> result.success(ScreenService.current?.frame())
                "lock" -> {
                    if (Build.VERSION.SDK_INT >= 27) { setShowWhenLocked(false); setTurnScreenOn(false) }
                    result.success(null)
                }
                "running" -> result.success(ScreenService.current != null)
                "stop" -> { stopService(Intent(this, ScreenService::class.java)); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    override fun onActivityResult(request: Int, code: Int, data: Intent?) {
        super.onActivityResult(request, code, data)
        if (request != 77) return
        val ok = code == Activity.RESULT_OK && data != null
        if (ok) {
            val svc = Intent(this, ScreenService::class.java).putExtra("code", code).putExtra("data", data)
            try {
                if (Build.VERSION.SDK_INT >= 26) startForegroundService(svc) else startService(svc)
            } catch (_: Exception) {
                pending?.success(false)
                pending = null
                return
            }
        }
        pending?.success(ok)
        pending = null
    }
}

class ScreenService : Service() {
    companion object {
        @Volatile
        var current: ScreenService? = null
    }

    private val frameLock = Any()
    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var reader: ImageReader? = null
    private var last: ByteArray? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, id: Int): Int {
        if (intent == null) { stopSelf(); return START_NOT_STICKY }
        val note = if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java)
                ?.createNotificationChannel(NotificationChannel("screen", "مشاركة الشاشة", NotificationManager.IMPORTANCE_LOW))
            Notification.Builder(this, "screen")
                .setContentTitle("المساعد شايف شاشتك")
                .setSmallIcon(android.R.drawable.ic_menu_view).build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
                .setContentTitle("المساعد شايف شاشتك")
                .setSmallIcon(android.R.drawable.ic_menu_view).build()
        }

        try {
            when {
                Build.VERSION.SDK_INT >= 30 -> {
                    val hasMic = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
                    val fgsType = if (hasMic) {
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                    } else {
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
                    }
                    startForeground(1, note, fgsType)
                }
                Build.VERSION.SDK_INT >= 29 -> startForeground(1, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
                else -> startForeground(1, note)
            }
        } catch (_: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }

        val data: Intent? = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra("data", Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra<Intent>("data")
        }
        if (data == null) { stopSelf(); return START_NOT_STICKY }
        val proj = try {
            getSystemService(MediaProjectionManager::class.java)
                ?.getMediaProjection(intent.getIntExtra("code", 0), data)
        } catch (_: Exception) {
            null
        }
        if (proj == null) { stopSelf(); return START_NOT_STICKY }
        projection = proj
        proj.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() = stopSelf()
        }, Handler(Looper.getMainLooper()))

        val m = resources.displayMetrics
        if (m.widthPixels <= 0 || m.heightPixels <= 0) { stopSelf(); return START_NOT_STICKY }
        val w = 720
        val h = max(1, m.heightPixels * w / m.widthPixels)
        try {
            val imgReader = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2)
            synchronized(frameLock) { reader = imgReader }
            display = proj.createVirtualDisplay("screen", w, h, m.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, imgReader.surface, null, null)
            current = this
        } catch (_: Exception) {
            stopSelf()
        }
        return START_NOT_STICKY
    }

    fun frame(): ByteArray? {
        synchronized(frameLock) {
            val r = reader ?: return last
            val image = try {
                r.acquireLatestImage()
            } catch (_: IllegalStateException) {
                return last
            } ?: return last
            image.use {
                val p = it.planes[0]
                if (p.pixelStride <= 0 || it.width <= 0 || it.height <= 0) return last
                val rowWidth = p.rowStride / p.pixelStride
                if (rowWidth < it.width) return last
                val full = Bitmap.createBitmap(rowWidth, it.height, Bitmap.Config.ARGB_8888)
                var cropped: Bitmap? = null
                try {
                    full.copyPixelsFromBuffer(p.buffer)
                    val target: Bitmap = if (rowWidth == it.width) {
                        full
                    } else {
                        val c = Bitmap.createBitmap(full, 0, 0, it.width, it.height)
                        cropped = c
                        c
                    }
                    val out = ByteArrayOutputStream()
                    target.compress(Bitmap.CompressFormat.JPEG, 60, out)
                    last = out.toByteArray()
                } finally {
                    if (cropped != null && cropped !== full) cropped.recycle()
                    full.recycle()
                }
            }
            return last
        }
    }

    override fun onDestroy() {
        current = null
        synchronized(frameLock) {
            display?.release()
            display = null
            reader?.close()
            reader = null
            last = null
        }
        projection?.stop()
        projection = null
        super.onDestroy()
    }
}
