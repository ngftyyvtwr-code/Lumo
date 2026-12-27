package com.pocketagent.pocket_agent

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.SystemClock
import android.util.DisplayMetrics
import android.view.Display
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class FocusCaptureService : Service() {
    companion object {
        const val ACTION_START = "com.pocketagent.pocket_agent.focus.START"
        const val ACTION_STOP = "com.pocketagent.pocket_agent.focus.STOP"
        const val EXTRA_RESULT_CODE = "projection_result_code"
        const val EXTRA_RESULT_DATA = "projection_result_data"

        private const val CHANNEL_ID = "focus_mode_capture_island_v2"
        private const val NOTIFICATION_ID = 7417
        private const val PREFS_NAME = "FlutterSharedPreferences"
        private const val STATE_KEY = "flutter.pocket_agent_state_v1"

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        var isPaused: Boolean = false
            private set

        @Volatile
        private var activeService: FocusCaptureService? = null

        fun handleWatchCommand(rawMessage: String): String {
            val command = try {
                if (rawMessage.startsWith("{")) JSONObject(rawMessage) else JSONObject().put("op", rawMessage)
            } catch (_: Exception) {
                JSONObject().put("op", rawMessage)
            }
            val op = command.optString("op", command.optString("cmd", "")).lowercase()
            val service = activeService
            if (op == "ping") {
                return service?.watchState("已连接")
                    ?: JSONObject().put("ok", true).put("pong", true).put("running", false).put("paused", false).toString()
            }
            return service?.handleWatchOperation(op)
                ?: JSONObject().put("ok", false).put("running", false).put("paused", false).put("error", "专注模式未运行").toString()
        }
    }

    private lateinit var captureThread: HandlerThread
    private lateinit var captureHandler: Handler
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val processingFrame = AtomicBoolean(false)

    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var lastFrameAt = 0L
    private var lastQuestionAt = 0L
    private var lastQuestionText = ""

    private lateinit var latinRecognizer: TextRecognizer
    private lateinit var chineseRecognizer: TextRecognizer

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            releaseCapture(stopProjection = false)
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    override fun onCreate() {
        super.onCreate()
        activeService = this
        captureThread = HandlerThread("LightyuFocusCapture").apply { start() }
        captureHandler = Handler(captureThread.looper)
        latinRecognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        chineseRecognizer = TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
        createNotificationChannel()
        WatchFocusBridge.start(applicationContext)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_START -> if (!isRunning) startCapture(intent)
        }
        return START_NOT_STICKY
    }

    private fun startCapture(intent: Intent) {
        try {
            startAsForeground()

            val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, 0)
            @Suppress("DEPRECATION")
            val resultData = intent.getParcelableExtra(EXTRA_RESULT_DATA) as? Intent
                ?: throw IllegalStateException("缺少系统屏幕授权数据")

            val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val mediaProjection = manager.getMediaProjection(resultCode, resultData)
                ?: throw IllegalStateException("系统没有授予屏幕读取权限")
            projection = mediaProjection
            mediaProjection.registerCallback(projectionCallback, captureHandler)

            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            (getSystemService(Context.DISPLAY_SERVICE) as DisplayManager)
                .getDisplay(Display.DEFAULT_DISPLAY)
                .getRealMetrics(metrics)

            val width = metrics.widthPixels.coerceAtLeast(1)
            val height = metrics.heightPixels.coerceAtLeast(1)
            val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 3)
            imageReader = reader
            reader.setOnImageAvailableListener(::onImageAvailable, captureHandler)

            isRunning = true
            isPaused = false
            virtualDisplay = mediaProjection.createVirtualDisplay(
                "Lightyu AI Focus Mode",
                width,
                height,
                metrics.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface,
                null,
                captureHandler,
            ) ?: throw IllegalStateException("无法创建屏幕读取通道")
            updateForegroundNotification()
        } catch (_: Exception) {
            isRunning = false
            releaseCapture()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    private fun onImageAvailable(reader: ImageReader) {
        val image = try {
            reader.acquireLatestImage()
        } catch (_: Exception) {
            null
        } ?: return

        val now = SystemClock.elapsedRealtime()
        if (isPaused || now - lastFrameAt < 2_200L || !processingFrame.compareAndSet(false, true)) {
            image.close()
            return
        }
        lastFrameAt = now

        val bitmap = try {
            imageToBitmap(image)
        } catch (_: Exception) {
            null
        } finally {
            image.close()
        }
        if (bitmap == null) {
            processingFrame.set(false)
            return
        }

        val input = InputImage.fromBitmap(bitmap, 0)
        val latinTask = latinRecognizer.process(input)
        val chineseTask = chineseRecognizer.process(input)
        Tasks.whenAllComplete(latinTask, chineseTask).addOnCompleteListener {
            val latinText = if (latinTask.isSuccessful) latinTask.result?.text.orEmpty() else ""
            val chineseText = if (chineseTask.isSuccessful) chineseTask.result?.text.orEmpty() else ""
            bitmap.recycle()

            val recognized = if (chineseText.any { it.code in 0x4E00..0x9FFF }) {
                chineseText
            } else {
                latinText.ifBlank { chineseText }
            }
            val question = recognized.replace(Regex("\\s+"), " ").trim()
            if (!isRunning || isPaused || !looksLikeQuestion(question) || shouldSkipDuplicate(question)) {
                processingFrame.set(false)
                return@addOnCompleteListener
            }

            lastQuestionText = question
            lastQuestionAt = SystemClock.elapsedRealtime()
            ioExecutor.execute {
                try {
                    val answer = askCurrentModel(question)
                    if (isRunning && !isPaused && !answer.isNullOrBlank() && !answer.contains("NO_QUESTION", ignoreCase = true)) {
                        sendToAstroBox(answer)
                    }
                } catch (_: Exception) {
                    // Focus mode has no phone popups. A later changed screen can be processed again.
                } finally {
                    processingFrame.set(false)
                }
            }
        }.addOnFailureListener {
            bitmap.recycle()
            processingFrame.set(false)
        }
    }

    private fun imageToBitmap(image: Image): Bitmap? {
        val plane = image.planes.firstOrNull() ?: return null
        val pixelStride = plane.pixelStride
        if (pixelStride <= 0) return null
        val paddedWidth = (plane.rowStride / pixelStride).coerceAtLeast(image.width)
        val padded = Bitmap.createBitmap(paddedWidth, image.height, Bitmap.Config.ARGB_8888)
        padded.copyPixelsFromBuffer(plane.buffer)
        val cropped = Bitmap.createBitmap(padded, 0, 0, image.width, image.height)
        if (cropped !== padded) padded.recycle()

        val longest = maxOf(cropped.width, cropped.height)
        if (longest <= 1440) return cropped

        val scale = 1440.0 / longest
        val scaled = Bitmap.createScaledBitmap(
            cropped,
            (cropped.width * scale).toInt().coerceAtLeast(1),
            (cropped.height * scale).toInt().coerceAtLeast(1),
            true,
        )
        if (scaled !== cropped) cropped.recycle()
        return scaled
    }

    private fun looksLikeQuestion(text: String): Boolean {
        if (text.length < 5) return false
        val lower = text.lowercase()
        val markers = listOf(
            "?", "？", "求解", "求出", "求值", "计算", "证明", "解方程", "为什么", "如何", "怎样", "多少",
            "判断", "选择", "填空", "补全", "写出", "分析", "说明", "简述", "solve", "calculate", "prove",
            "why", "how", "find", "what is",
        )
        if (markers.any(lower::contains)) return true
        return Regex("\\d.{0,30}[=＋+×*/^]").containsMatchIn(text)
    }

    private fun shouldSkipDuplicate(text: String): Boolean {
        val now = SystemClock.elapsedRealtime()
        if (now - lastQuestionAt < 4_000L) return true
        if (lastQuestionText.isBlank()) return false
        if (text == lastQuestionText) return true
        return now - lastQuestionAt < 30_000L && similarity(text, lastQuestionText) > 0.92
    }

    private fun similarity(first: String, second: String): Double {
        fun grams(value: String): Set<String> {
            val compact = value.replace(" ", "")
            if (compact.length < 2) return setOf(compact)
            return (0 until compact.length - 1).mapTo(HashSet()) {
                compact.substring(it, it + 2)
            }
        }

        val a = grams(first)
        val b = grams(second)
        if (a.isEmpty() || b.isEmpty()) return 0.0
        return a.intersect(b).size.toDouble() / a.union(b).size.toDouble()
    }

    private data class ModelConfig(val baseUrl: String, val apiKey: String, val model: String)

    private fun currentModel(): ModelConfig? {
        val raw = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(STATE_KEY, null) ?: return null
        val state = JSONObject(raw)
        val channels = state.optJSONArray("channels") ?: return null
        if (channels.length() == 0) return null
        val selectedId = state.optString("currentChannelId", "")
        var selected: JSONObject? = null
        for (index in 0 until channels.length()) {
            val channel = channels.optJSONObject(index) ?: continue
            if (channel.optString("id") == selectedId) {
                selected = channel
                break
            }
        }
        val channel = selected ?: channels.optJSONObject(0) ?: return null
        val baseUrl = channel.optString("baseUrl").trim()
        var apiKey = channel.optString("apiKey").trim()
        if (apiKey.isEmpty()) {
            // 完整版把 API Key 加密后存为 apiKeyEnc（Android Keystore AES-GCM）
            val enc = channel.optString("apiKeyEnc").trim()
            if (enc.isNotEmpty()) {
                apiKey = KeyStoreCrypto.decrypt(enc)?.trim().orEmpty()
            }
        }
        val model = channel.optString("model").trim()
        if (baseUrl.isEmpty() || apiKey.isEmpty() || model.isEmpty()) return null
        return ModelConfig(baseUrl, apiKey, model)
    }

    private fun askCurrentModel(screenText: String): String? {
        val config = currentModel() ?: return null
        var base = config.baseUrl.trimEnd('/')
        if (base.endsWith("/chat/completions")) {
            base = base.removeSuffix("/chat/completions")
        }
        if (!base.startsWith("http://") && !base.startsWith("https://")) {
            base = "https://$base"
        }

        val systemPrompt =
            "你是 Lumo 专注模式。下面是用户当前手机屏幕的 OCR 文字。只在屏幕中出现明确题目、问题或待解任务时作答；若没有明确问题，只返回 [NO_QUESTION]。识别文字有误时可按上下文修正。用简体中文简洁回答，适合手环阅读，最多约 180 字；计算题给出关键步骤。不要要求操作手机，也不要复述无关屏幕内容。"
        val messages = JSONArray()
            .put(JSONObject().put("role", "system").put("content", systemPrompt))
            .put(
                JSONObject().put(
                    "role",
                    "user",
                ).put("content", "当前屏幕文字：\n${screenText.take(4_500)}"),
            )
        val payload = JSONObject()
            .put("model", config.model)
            .put("messages", messages)
            .put("temperature", 0.2)
            .put("stream", false)

        val connection = URL("$base/chat/completions").openConnection() as HttpURLConnection
        return try {
            connection.requestMethod = "POST"
            connection.connectTimeout = 15_000
            connection.readTimeout = 60_000
            connection.doOutput = true
            connection.setRequestProperty("Authorization", "Bearer ${config.apiKey}")
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            connection.setRequestProperty("Accept", "application/json")
            connection.outputStream.use { output ->
                output.write(payload.toString().toByteArray(StandardCharsets.UTF_8))
            }
            if (connection.responseCode !in 200..299) return null
            val response = connection.inputStream.bufferedReader(StandardCharsets.UTF_8).use { it.readText() }
            val content = JSONObject(response)
                .optJSONArray("choices")
                ?.optJSONObject(0)
                ?.optJSONObject("message")
                ?.optString("content")
                ?.trim()
                .orEmpty()
            content.ifBlank { null }
        } finally {
            connection.disconnect()
        }
    }

    private fun sendToAstroBox(answer: String) {
        if (!isRunning || isPaused) return
        val compact = answer.replace(Regex("\\s+"), " ").trim()
        if (compact.isEmpty()) return
        val safeAnswer = truncateCodePoints(compact, 230)
        val payload = JSONObject()
            .put("title", "专注模式")
            .put("text", safeAnswer)
            .toString()
            .toByteArray(StandardCharsets.UTF_8)
        val connection = URL("http://127.0.0.1:42873/notify").openConnection() as HttpURLConnection
        try {
            connection.requestMethod = "POST"
            connection.connectTimeout = 2_000
            connection.readTimeout = 2_000
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            connection.outputStream.use { it.write(payload) }
            connection.responseCode
        } finally {
            connection.disconnect()
        }
    }

    private fun truncateCodePoints(text: String, limit: Int): String {
        val count = text.codePointCount(0, text.length)
        if (count <= limit) return text
        return text.substring(0, text.offsetByCodePoints(0, limit - 1)) + "…"
    }

    private fun startAsForeground() {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "专注模式",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "屏幕只读识别运行状态，可从这里停止专注模式"
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
        }
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    private fun buildNotification(): Notification {
        val stopIntent = Intent(this, FocusCaptureService::class.java).apply { action = ACTION_STOP }
        val stopPendingIntent = PendingIntent.getService(
            this,
            NOTIFICATION_ID,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            Notification.Builder(this)
        }
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openAppPendingIntent = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID + 1,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = builder
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setContentTitle("Lumo 专注模式")
            .setContentText(if (isPaused) "已暂停屏幕识别；可从手环继续" else "正在只读识别屏幕；答案只发送到手环")
            .setContentIntent(openAppPendingIntent)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setPriority(Notification.PRIORITY_LOW)
            .addAction(android.R.drawable.ic_media_pause, "停止", stopPendingIntent)
            .build()
        HyperIslandNotification.attach(
            this,
            notification,
            frontTitle = "Lumo",
            title = if (isPaused) "已暂停" else "正在识别",
            content = if (isPaused) "可从手环继续" else "答案只发送到手环",
            islandTimeoutSeconds = 43_200,
        )
        return notification
    }

    private fun watchState(message: String): String = JSONObject()
        .put("ok", true)
        .put("running", isRunning)
        .put("paused", isPaused)
        .put("message", message)
        .toString()

    private fun handleWatchOperation(op: String): String {
        when (op) {
            "focus_status", "status" -> return watchState(if (isRunning) if (isPaused) "已暂停" else "正在识别" else "专注模式未运行")
            "focus_pause", "pause" -> {
                if (isRunning) {
                    isPaused = true
                    updateForegroundNotification()
                }
                return watchState(if (isRunning) "已暂停" else "专注模式未运行")
            }
            "focus_resume", "resume" -> {
                if (isRunning) {
                    isPaused = false
                    lastQuestionAt = 0L
                    lastQuestionText = ""
                    updateForegroundNotification()
                }
                return watchState(if (isRunning) "继续识别" else "专注模式未运行")
            }
            else -> return JSONObject()
                .put("ok", false)
                .put("running", isRunning)
                .put("paused", isPaused)
                .put("error", "不支持的手环指令")
                .toString()
        }
    }

    private fun updateForegroundNotification() {
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification())
    }

    private fun releaseCapture(stopProjection: Boolean = true) {
        isRunning = false
        isPaused = false
        imageReader?.setOnImageAvailableListener(null, null)
        imageReader?.close()
        imageReader = null
        virtualDisplay?.release()
        virtualDisplay = null
        val activeProjection = projection
        projection = null
        if (activeProjection != null) {
            try {
                activeProjection.unregisterCallback(projectionCallback)
                if (stopProjection) activeProjection.stop()
            } catch (_: Exception) {
            }
        }
    }

    override fun onDestroy() {
        releaseCapture()
        if (activeService === this) activeService = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        if (::latinRecognizer.isInitialized) latinRecognizer.close()
        if (::chineseRecognizer.isInitialized) chineseRecognizer.close()
        ioExecutor.shutdownNow()
        if (::captureThread.isInitialized) captureThread.quitSafely()
        super.onDestroy()
    }
}
