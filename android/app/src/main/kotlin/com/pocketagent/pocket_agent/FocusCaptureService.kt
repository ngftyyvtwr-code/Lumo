package com.pocketagent.pocket_agent

import android.app.KeyguardManager
import android.app.Notification
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.PowerManager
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
        /// 读屏通道：accessibility = 无障碍截图（免投屏、无系统授权弹窗）；projection = 系统屏幕共享（兜底）
        const val EXTRA_CAPTURE_MODE = "focus_capture_mode"
        const val MODE_ACCESSIBILITY = "accessibility"
        const val MODE_PROJECTION = "projection"
        fun resourceStatus(): Map<String, Any> {
            val service = activeService
            val budget = service?.budget
            return mapOf(
                "mode" to when {
                    service == null || !isRunning -> "off"
                    isPaused -> "safe"
                    else -> budget?.mode.orEmpty()
                },
                "intervalMs" to if (isRunning && !isPaused) budget?.intervalMs ?: 0L else 0L,
                "reason" to if (isPaused) service?.pauseReason.orEmpty() else budget?.reason.orEmpty(),
                "frames" to (service?.frameCount ?: 0L),
                "checks" to (service?.tickCount ?: 0L),
            )
        }

        private const val CHANNEL_ID = "focus_mode_capture_island_v2"
        private const val NOTIFICATION_ID = 7417
        private const val PREFS_NAME = "FlutterSharedPreferences"
        private const val STATE_KEY = "flutter.pocket_agent_state_v1"

        /** 当前（或最近一次）专注模式使用的读屏通道；未运行为空字符串。 */
        @Volatile var captureMode: String = ""
            private set

        /** 专注模式运行期间是否禁用 Lumo 自己的悬浮窗（悬浮光标等）；默认开启，可在专注模式卡片关闭。 */
        @Volatile private var blockOverlaysEnabled: Boolean = true

        fun setOverlayBlockEnabled(context: Context?, enabled: Boolean) {
            blockOverlaysEnabled = enabled
            if (enabled) {
                if (isRunning) {
                    try { WatchMouse.suppressOverlayForFocus() } catch (_: Exception) {}
                }
            } else {
                try { WatchMouse.releaseOverlaySuppression() } catch (_: Exception) {}
            }
        }

        private fun applyOverlayBlock() {
            if (blockOverlaysEnabled) {
                try { WatchMouse.suppressOverlayForFocus() } catch (_: Exception) {}
            } else {
                try { WatchMouse.releaseOverlaySuppression() } catch (_: Exception) {}
            }
        }

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        var isPaused: Boolean = false
            private set

        @Volatile
        private var activeService: FocusCaptureService? = null

        @Volatile var deliveryStatus = ""
            private set

        @Volatile private var syncEnabled = true

        fun setSyncEnabled(enabled: Boolean) {
            syncEnabled = enabled
            activeService?.apply {
                epoch.incrementAndGet()
                lastQuestionText = ""
                lastQuestionAt = 0L
                deliveryStatus = if (enabled) "" else "手环消息已关闭，已停止识别"
                updateForegroundNotification()
            }
        }

        fun accessibilityLost() {
            if (captureMode == MODE_ACCESSIBILITY) {
                activeService?.pauseForPrivacy("无障碍服务已断开，请恢复授权后手动继续")
            }
        }

        fun connectionChanged() {
            val service = activeService ?: return
            if (!isRunning) return
            val ready = WatchFocusBridge.readyForDelivery()
            if (service.lastReady && !ready) {
                service.epoch.incrementAndGet()
                service.lastQuestionText = ""
                service.lastQuestionAt = 0L
                deliveryStatus = ""
            }
            service.lastReady = ready
            if (service.notificationLine() != service.lastNotice) service.updateForegroundNotification()
        }

        fun displayStatus(): String {
            val bridge = WatchFocusBridge.diagnostics()
            return when {
                !isRunning -> deliveryStatus
                isPaused -> activeService?.pauseReason.orEmpty()
                !syncEnabled -> "手环消息已关闭，已停止识别"
                !bridge.optBoolean("reachable") -> "等待 AstroBox 插件响应，暂不识别"
                bridge.optBoolean("multiple") -> "连接了多台设备，请在 AstroBox 只保留目标手环"
                !bridge.optBoolean("connected") -> "等待手环连接，暂不识别"
                else -> deliveryStatus
            }
        }

        private const val FOCUS_PREFS = "pocket_focus_prefs"
        private const val PREF_CAPTURE_MODE = "preferred_capture_mode"

        /** 用户在专注模式卡片里选择的读屏方式：accessibility = 无障碍截图（默认）；projection = 系统屏幕共享。 */
        fun preferredCaptureMode(context: Context): String {
            return try {
                val mode = context.getSharedPreferences(FOCUS_PREFS, Context.MODE_PRIVATE)
                    .getString(PREF_CAPTURE_MODE, MODE_ACCESSIBILITY)
                if (mode == MODE_PROJECTION) MODE_PROJECTION else MODE_ACCESSIBILITY
            } catch (_: Exception) {
                MODE_ACCESSIBILITY
            }
        }

        private fun watchOpReply(
            ok: Boolean,
            running: Boolean,
            paused: Boolean,
            message: String,
            error: String? = null
        ): String {
            val out = JSONObject().put("ok", ok).put("running", running).put("paused", paused).put("message", message)
            if (error != null) out.put("error", error)
            return out.toString()
        }

        private fun watchSyncEnabled(context: Context): Boolean = try {
            val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).getString(STATE_KEY, null)
            raw == null || JSONObject(raw).optBoolean("watchAutoSync", true)
        } catch (_: Exception) { true }

        /** 手环发起的「开启专注模式」：读屏方式为无障碍截图且无障碍可用时免弹窗启动。 */
        private fun requestWatchStart(context: Context?): String {
            if (isRunning) return watchOpReply(true, true, isPaused, if (isPaused) "已暂停" else "正在识别")
            if (context == null) return watchOpReply(false, false, false, "无法开启专注模式", "请先打开 Lumo")
            if (!watchSyncEnabled(context)) {
                return watchOpReply(false, false, false, "无法开启专注模式", "请先打开手环消息同步")
            }
            if (preferredCaptureMode(context) != MODE_ACCESSIBILITY) {
                return watchOpReply(false, false, false, "无法开启专注模式", "屏幕共享需在 Lumo 开启")
            }
            if (Build.VERSION.SDK_INT < 30 || PocketAccessibilityService.instance == null) {
                return watchOpReply(false, false, false, "无法开启专注模式", "请先开启 Lumo 无障碍")
            }
            return try {
                val intent = Intent(context, FocusCaptureService::class.java).apply {
                    action = ACTION_START
                    putExtra(EXTRA_CAPTURE_MODE, MODE_ACCESSIBILITY)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                watchOpReply(true, isRunning, isPaused, "正在开启专注模式")
            } catch (_: Throwable) {
                watchOpReply(false, isRunning, isPaused, "无法开启专注模式", "请先打开 Lumo")
            }
        }

        /** 手环发起的「关闭专注模式」：直接停服务，不依赖界面。 */
        private fun requestWatchStop(context: Context?): String {
            if (!isRunning) return watchOpReply(true, false, false, "专注模式未运行")
            if (context == null) return watchOpReply(false, true, isPaused, "无法关闭专注模式", "请稍后重试")
            return try {
                context.stopService(Intent(context, FocusCaptureService::class.java))
                watchOpReply(true, false, false, "正在关闭专注模式")
            } catch (_: Throwable) {
                watchOpReply(false, isRunning, isPaused, "无法关闭专注模式", "请稍后重试")
            }
        }

        fun handleWatchCommand(rawMessage: String, context: Context? = null): String {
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
            if (op == "focus_start" || op == "focus_on" || op == "start_focus") return requestWatchStart(context)
            if (op == "focus_stop" || op == "focus_off" || op == "stop_focus") return requestWatchStop(context)
            return service?.handleWatchOperation(op)
                ?: JSONObject().put("ok", false).put("running", false).put("paused", false).put("error", "专注模式未运行").toString()
        }

        /** 把一张整屏位图缩到长边 ≤1440 后交还（会回收传入的位图，若发生缩放）。 */
        internal fun scaleForOcr(source: Bitmap): Bitmap {
            val longest = maxOf(source.width, source.height)
            if (longest <= 1440) return source
            val scale = 1440.0 / longest
            val scaled = Bitmap.createScaledBitmap(
                source,
                (source.width * scale).toInt().coerceAtLeast(1),
                (source.height * scale).toInt().coerceAtLeast(1),
                true,
            )
            if (scaled !== source) source.recycle()
            return scaled
        }

        /**
         * 免投屏读屏自检：用无障碍截图抓一帧当前屏幕并跑一遍 OCR，不依赖手环 / AstroBox 连接。
         * 结果在主线程回调：{ok, mode, text, chars, width, height, ms} 或 {ok:false, error}。
         */
        fun probeAccessibilityRead(cb: (Map<String, Any>) -> Unit) {
            val main = Handler(android.os.Looper.getMainLooper())
            fun fail(message: String) = main.post { cb(mapOf("ok" to false, "error" to message)) }
            if (Build.VERSION.SDK_INT < 30) {
                fail("Android 11 以下不支持无障碍免投屏读屏")
                return
            }
            val svc = PocketAccessibilityService.instance
            if (svc == null) {
                fail("无障碍服务未连接，请先在系统设置里开启 Lumo 无障碍")
                return
            }
            val startedAt = SystemClock.elapsedRealtime()
            svc.takeFocusScreenshot { bmp, code ->
                if (bmp == null) {
                    fail(svc.describeScreenshotError(code))
                    return@takeFocusScreenshot
                }
                val scaled = try {
                    scaleForOcr(bmp)
                } catch (t: Throwable) {
                    if (!bmp.isRecycled) bmp.recycle()
                    fail("截图缩放失败：" + (t.message ?: t.javaClass.simpleName))
                    return@takeFocusScreenshot
                }
                val width = scaled.width
                val height = scaled.height
                val latin: TextRecognizer?
                val chinese: TextRecognizer?
                try {
                    latin = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
                    chinese = TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
                } catch (t: Throwable) {
                    if (!scaled.isRecycled) scaled.recycle()
                    fail("文字识别组件初始化失败：" + (t.message ?: t.javaClass.simpleName))
                    return@takeFocusScreenshot
                }
                val input = InputImage.fromBitmap(scaled, 0)
                val latinTask = latin.process(input)
                val chineseTask = chinese.process(input)
                Tasks.whenAllComplete(latinTask, chineseTask).addOnCompleteListener {
                    val lt = if (latinTask.isSuccessful) latinTask.result?.text.orEmpty() else ""
                    val ct = if (chineseTask.isSuccessful) chineseTask.result?.text.orEmpty() else ""
                    try { scaled.recycle() } catch (_: Exception) {}
                    try { latin.close() } catch (_: Exception) {}
                    try { chinese.close() } catch (_: Exception) {}
                    val recognized = if (ct.any { it.code in 0x4E00..0x9FFF }) ct else lt.ifBlank { ct }
                    val text = recognized.replace(Regex("\\s+"), " ").trim()
                    val elapsed = SystemClock.elapsedRealtime() - startedAt
                    main.post {
                        cb(
                            mapOf(
                                "ok" to true,
                                "mode" to MODE_ACCESSIBILITY,
                                "text" to text.take(600),
                                "chars" to text.length,
                                "width" to width,
                                "height" to height,
                                "ms" to elapsed,
                            )
                        )
                    }
                }
            }
        }
    }

    private lateinit var captureThread: HandlerThread
    private lateinit var captureHandler: Handler
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val processingFrame = AtomicBoolean(false)
    private var lastReady = false
    @Volatile private var lastNotice = ""

    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    @Volatile private var lastFrameAt = 0L
    @Volatile private var frameCount = 0L
    @Volatile private var tickCount = 0L
    @Volatile private var pauseReason = ""
    @Volatile private var budget = FocusResourcePolicy.evaluate(true, false, false, -1, 0)
    @Volatile private var lastBudgetAt = -1L

    private val privacyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_SCREEN_OFF) {
                pauseForPrivacy("屏幕已关闭或锁定，请解锁后手动继续")
            } else if (isRunning && !isPaused) {
                refreshBudget(SystemClock.elapsedRealtime(), force = true)
            }
        }
    }

    private fun refreshBudget(now: Long, force: Boolean = false): Boolean {
        if (force || lastBudgetAt < 0L || now - lastBudgetAt >= 2_000L) {
            val manager = getSystemService(PowerManager::class.java)
            val keyguard = getSystemService(KeyguardManager::class.java)
            val thermal = if (Build.VERSION.SDK_INT >= 29) {
                runCatching { manager.currentThermalStatus }.getOrDefault(0)
            } else 0
            val battery = runCatching {
                getSystemService(BatteryManager::class.java).getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
            }.getOrDefault(-1)
            budget = FocusResourcePolicy.evaluate(
                manager.isInteractive, keyguard.isKeyguardLocked, manager.isPowerSaveMode, battery, thermal)
            lastBudgetAt = now
        }
        if (budget.blocked) {
            if (isPaused) pauseReason = budget.reason else pauseForPrivacy(budget.reason)
            return false
        }
        return true
    }

    private fun mayRead(): Boolean = isRunning && activeService === this && !isPaused &&
        syncEnabled && WatchFocusBridge.readyForDelivery()

    private fun beginFrame(now: Long): Boolean {
        if (!mayRead() || !budget.due(now, lastFrameAt) || processingFrame.get()) return false
        if (!refreshBudget(now, force = true) || !budget.due(now, lastFrameAt) || !mayRead()) return false
        if (!processingFrame.compareAndSet(false, true)) return false
        lastFrameAt = now
        frameCount++
        return true
    }
    private val epoch = java.util.concurrent.atomic.AtomicInteger()
    @Volatile private var lastQuestionAt = 0L
    @Volatile private var lastQuestionText = ""

    private lateinit var latinRecognizer: TextRecognizer
    private lateinit var chineseRecognizer: TextRecognizer

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            releaseCapture(stopProjection = false)
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    // A paused service does not poll. Resume explicitly schedules the next check.
    private val accessibilityTick = object : Runnable {
        override fun run() {
            if (!isRunning || isPaused || activeService !== this@FocusCaptureService ||
                captureMode != MODE_ACCESSIBILITY) return
            tickCount++
            val now = SystemClock.elapsedRealtime()
            if (!refreshBudget(now)) return
            if (beginFrame(now)) grabAccessibilityFrame()
            if (!isRunning || isPaused) return
            val delay = if (!mayRead()) FocusResourcePolicy.IDLE_MS
                else (lastFrameAt + budget.intervalMs - now).coerceAtLeast(1_000L)
            captureHandler.removeCallbacks(this)
            captureHandler.postDelayed(this, delay)
        }
    }

    private fun grabAccessibilityFrame() {
        val svc = PocketAccessibilityService.instance
        if (svc == null) {
            processingFrame.set(false)
            pauseForPrivacy("无障碍服务已断开，请恢复授权后手动继续")
            return
        }
        val frameEpoch = epoch.get()
        svc.takeFocusScreenshot { bmp, code ->
            if (bmp == null) {
                processingFrame.set(false)
                if (isRunning && !isPaused && activeService === this && epoch.get() == frameEpoch) {
                    if (code != android.accessibilityservice.AccessibilityService.ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT) {
                        when (code) {
                            android.accessibilityservice.AccessibilityService.ERROR_TAKE_SCREENSHOT_SECURE_WINDOW ->
                                pauseForPrivacy("当前窗口受保护，请离开后手动继续")
                            android.accessibilityservice.AccessibilityService.ERROR_TAKE_SCREENSHOT_NO_ACCESSIBILITY_ACCESS ->
                                pauseForPrivacy("截图权限已失效，请恢复授权后手动继续")
                            else -> deliveryStatus = "免投屏读屏失败：" + svc.describeScreenshotError(code)
                        }
                    }
                }
                return@takeFocusScreenshot
            }
            val accepted = captureHandler.post {
                if (!mayRead() || captureMode != MODE_ACCESSIBILITY || epoch.get() != frameEpoch) {
                    bmp.recycle()
                    processingFrame.set(false)
                    return@post
                }
                val scaled = try {
                    scaleForOcr(bmp)
                } catch (_: Throwable) {
                    if (!bmp.isRecycled) bmp.recycle()
                    processingFrame.set(false)
                    return@post
                }
                runOcr(scaled, frameEpoch)
            }
            if (!accepted) {
                bmp.recycle()
                processingFrame.set(false)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        activeService = this
        deliveryStatus = ""
        syncEnabled = try {
            val raw = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).getString(STATE_KEY, null)
            raw != null && JSONObject(raw).optBoolean("watchAutoSync", true)
        } catch (_: Exception) { false }
        blockOverlaysEnabled = try {
            val raw = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).getString(STATE_KEY, null)
            raw == null || JSONObject(raw).optBoolean("focusBlockOverlays", true)
        } catch (_: Exception) { true }
        captureThread = HandlerThread("LightyuFocusCapture").apply { start() }
        captureHandler = Handler(captureThread.looper)
        try {
            latinRecognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
            chineseRecognizer = TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
        } catch (_: Exception) {
            deliveryStatus = "文字识别组件初始化失败，请重新打开专注模式"
        }
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF).apply {
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            addAction(Intent.ACTION_BATTERY_LOW)
            addAction(Intent.ACTION_BATTERY_OKAY)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(privacyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(privacyReceiver, filter)
        }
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
            // 读屏方式完全按调用方选择执行，不再自动「优先无障碍、失败回退投屏」。
            val requestedMode = intent.getStringExtra(EXTRA_CAPTURE_MODE) ?: MODE_PROJECTION
            val useAccessibility = requestedMode == MODE_ACCESSIBILITY
            if (useAccessibility && (Build.VERSION.SDK_INT < 30 || PocketAccessibilityService.instance == null)) {
                throw IllegalStateException("无障碍服务未开启，无法使用无障碍截图")
            }
            captureMode = if (useAccessibility) MODE_ACCESSIBILITY else MODE_PROJECTION
            startAsForeground()
            check(::latinRecognizer.isInitialized && ::chineseRecognizer.isInitialized)
            check(refreshBudget(SystemClock.elapsedRealtime(), force = true)) { budget.reason }

            if (useAccessibility) {
                isPaused = false
                isRunning = true
                deliveryStatus = ""
                applyOverlayBlock()
                lastReady = WatchFocusBridge.readyForDelivery()
                WatchFocusBridge.refresh()
                try { WatchBandBridge.start(applicationContext) } catch (_: Exception) {}
                updateForegroundNotification()
                captureHandler.removeCallbacks(accessibilityTick)
                captureHandler.postDelayed(accessibilityTick, 400L)
                return
            }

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
            isPaused = false
            isRunning = true
            applyOverlayBlock()
            lastReady = WatchFocusBridge.readyForDelivery()
            WatchFocusBridge.refresh()
            try { WatchBandBridge.start(applicationContext) } catch (_: Exception) {}
            updateForegroundNotification()
        } catch (e: Exception) {
            if (deliveryStatus.isBlank()) deliveryStatus = e.message?.takeIf { it.isNotBlank() } ?: "屏幕读取启动失败，请重新授权"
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
        if (!beginFrame(now)) {
            image.close()
            return
        }
        val frameEpoch = epoch.get()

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
        runOcr(bitmap, frameEpoch)
    }

    /** 对一帧已缩放的屏幕位图跑 OCR，并通过现有链路识别题目、请求模型、发送答案。 */
    private fun runOcr(bitmap: Bitmap, frameEpoch: Int) {
        fun current() = isRunning && !isPaused && syncEnabled && activeService === this && epoch.get() == frameEpoch
        if (!current()) {
            bitmap.recycle()
            processingFrame.set(false)
            return
        }
        try {
            val input = InputImage.fromBitmap(bitmap, 0)
            val latinTask = latinRecognizer.process(input)
            val chineseTask = chineseRecognizer.process(input)
            Tasks.whenAllComplete(latinTask, chineseTask).addOnCompleteListener {
                bitmap.recycle()
                var scheduled = false
                try {
                    if (!current()) return@addOnCompleteListener
                    val latin = if (latinTask.isSuccessful) latinTask.result?.text.orEmpty() else ""
                    val chinese = if (chineseTask.isSuccessful) chineseTask.result?.text.orEmpty() else ""
                    val recognized = if (chinese.any { it.code in 0x4E00..0x9FFF }) chinese else latin.ifBlank { chinese }
                    val question = recognized.replace(Regex("\\s+"), " ").trim()
                    if (!looksLikeQuestion(question) || shouldSkipDuplicate(question)) return@addOnCompleteListener
                    lastQuestionText = question
                    lastQuestionAt = SystemClock.elapsedRealtime()
                    ioExecutor.execute {
                        try {
                            if (!current() || !WatchFocusBridge.readyForDelivery()) return@execute
                            deliveryStatus = "已识别问题，正在等待模型回答"
                            val answer = askCurrentModel(question, ::current)
                            if (!current()) return@execute
                            val result = when {
                                answer.isNullOrBlank() -> "模型未返回回答，请检查所选渠道"
                                answer.contains("NO_QUESTION", ignoreCase = true) -> "等待新的问题"
                                !WatchFocusBridge.readyForDelivery() -> "手环已断开，本次回答未发送"
                                else -> sendToAstroBox(answer, ::current)
                            }
                            if (current()) deliveryStatus = result
                        } catch (_: Exception) {
                            if (current()) deliveryStatus = "模型请求失败，请检查网络或渠道"
                        } finally {
                            processingFrame.set(false)
                        }
                    }
                    scheduled = true
                } catch (_: Exception) {
                    if (current()) deliveryStatus = "识别中断，请稍后重试"
                } finally {
                    if (!scheduled) processingFrame.set(false)
                }
            }
        } catch (_: Exception) {
            // The service may have stopped while ML Kit was accepting a frame.
            if (!bitmap.isRecycled) bitmap.recycle()
            processingFrame.set(false)
            if (current()) deliveryStatus = "文字识别暂时不可用"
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
        return scaleForOcr(cropped)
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
            if (enc.startsWith("plainb64:")) {
                apiKey = String(android.util.Base64.decode(enc.removePrefix("plainb64:"), android.util.Base64.DEFAULT), Charsets.UTF_8).trim()
            } else if (enc.isNotEmpty()) {
                apiKey = KeyStoreCrypto.decrypt(enc)?.trim().orEmpty()
            }
        }
        val model = channel.optString("model").trim()
        if (baseUrl.isEmpty() || apiKey.isEmpty() || model.isEmpty()) return null
        return ModelConfig(baseUrl, apiKey, model)
    }

    private fun askCurrentModel(screenText: String, current: () -> Boolean): String? {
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
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 15_000
            connection.readTimeout = 60_000
            connection.doOutput = true
            connection.setRequestProperty("Authorization", "Bearer ${config.apiKey}")
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            connection.setRequestProperty("Accept", "application/json")
            if (!current() || !mayRead()) return null
            connection.outputStream.use { output ->
                if (!current() || !mayRead()) return null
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

    private fun sendToAstroBox(answer: String, current: () -> Boolean): String {
        if (!current() || !mayRead()) return "已取消发送"
        val compact = answer.replace(Regex("\\s+"), " ").trim()
        if (compact.isEmpty()) return "没有可发送的内容"
        val safeAnswer = truncateCodePoints(compact, 230)
        val payload = JSONObject()
            .put("title", "专注模式")
            .put("text", safeAnswer)
            .toString()
            .toByteArray(StandardCharsets.UTF_8)
        val connection = URL("http://127.0.0.1:42873/notify")
            .openConnection(java.net.Proxy.NO_PROXY) as HttpURLConnection
        return try {
            connection.requestMethod = "POST"
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 1500
            connection.readTimeout = 5000
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            if (!current() || !mayRead()) return "已取消发送"
            connection.outputStream.use {
                if (!current() || !mayRead()) return "已取消发送"
                it.write(payload)
            }
            when (connection.responseCode) {
                in 200..299 -> {
                    val result = JSONObject(connection.inputStream.bufferedReader().use { it.readText() })
                    if (result.optBoolean("ok")) "回答已交给 AstroBox，请在手环查看" else "AstroBox 未接受回答"
                }
                409 -> "请在 AstroBox 只连接目标手环，本次回答未发送"
                401, 403 -> "请在 AstroBox 中允许穿戴设备通知"
                else -> "手环通知发送失败，请检查 AstroBox"
            }
        } catch (_: Exception) {
            "未收到 AstroBox 回执，请检查手环通知"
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
        if (Build.VERSION.SDK_INT >= 34) {
            val type = if (captureMode == MODE_ACCESSIBILITY) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            } else {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            }
            startForeground(NOTIFICATION_ID, notification, type)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            if (captureMode == MODE_ACCESSIBILITY) {
                startForeground(NOTIFICATION_ID, notification)
            } else {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
                )
            }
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

    private fun notificationLine(): String = when {
        !isRunning && captureMode == MODE_PROJECTION -> "正在准备屏幕共享"
        !isRunning -> "正在准备读屏"
        isPaused -> pauseReason.ifBlank { "已暂停识别，可从手机或手环继续" }
        !syncEnabled || !WatchFocusBridge.readyForDelivery() -> displayStatus()
        captureMode == MODE_ACCESSIBILITY -> "正在免投屏识别屏幕，答案将发送到手环"
        else -> "正在识别屏幕，答案将发送到手环"
    }

    private fun buildNotification(): Notification {
        val line = notificationLine()
        lastNotice = line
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
            .setContentText(line)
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
            title = when {
                isPaused -> "已暂停"
                !isRunning || !syncEnabled || !WatchFocusBridge.readyForDelivery() -> "等待中"
                else -> "正在识别"
            },
            content = line,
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

    @Synchronized private fun pauseForPrivacy(reason: String) {
        if (!isRunning || activeService !== this || isPaused) return
        pauseReason = reason
        lastQuestionText = ""
        lastQuestionAt = 0L
        handleWatchOperation("pause")
    }

    @Synchronized private fun handleWatchOperation(op: String): String {
        when (op) {
            "focus_status", "status" -> return watchState(if (isRunning) if (isPaused) "已暂停" else "正在识别" else "专注模式未运行")
            "focus_pause", "pause" -> {
                if (isRunning && !isPaused) {
                    isPaused = true
                    captureHandler.removeCallbacks(accessibilityTick)
                    epoch.incrementAndGet()
                    WatchFocusBridge.refresh()
                    updateForegroundNotification()
                }
                return watchState(if (isRunning) "已暂停" else "专注模式未运行")
            }
            "focus_resume", "resume" -> {
                if (isRunning && isPaused) {
                    if (captureMode == MODE_ACCESSIBILITY && PocketAccessibilityService.instance == null) {
                        pauseReason = "无障碍服务已断开，请恢复授权后手动继续"
                        updateForegroundNotification()
                        return watchOpReply(false, true, true, pauseReason)
                    }
                    if (!refreshBudget(SystemClock.elapsedRealtime(), force = true)) {
                        updateForegroundNotification()
                        return watchOpReply(false, true, true, pauseReason)
                    }
                    pauseReason = ""
                    epoch.incrementAndGet()
                    deliveryStatus = ""
                    isPaused = false
                    if (captureMode == MODE_ACCESSIBILITY) {
                        captureHandler.removeCallbacks(accessibilityTick)
                        captureHandler.postDelayed(accessibilityTick, 400L)
                    }
                    WatchFocusBridge.refresh()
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
        if (!isRunning || activeService !== this) return
        try {
            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification())
        } catch (_: Exception) { lastNotice = "" }
    }

    @Synchronized private fun releaseCapture(stopProjection: Boolean = true) {
        isRunning = false
        epoch.incrementAndGet()
        try { WatchMouse.releaseOverlaySuppression() } catch (_: Exception) {}
        if (::captureHandler.isInitialized) captureHandler.removeCallbacks(accessibilityTick)
        captureMode = ""
        WatchFocusBridge.refresh()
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
        runCatching { unregisterReceiver(privacyReceiver) }
        releaseCapture()
        if (activeService === this) activeService = null
        WatchBandBridge.stop()
        stopForeground(STOP_FOREGROUND_REMOVE)
        if (::latinRecognizer.isInitialized) latinRecognizer.close()
        if (::chineseRecognizer.isInitialized) chineseRecognizer.close()
        ioExecutor.shutdownNow()
        if (::captureThread.isInitialized) captureThread.quitSafely()
        super.onDestroy()
    }
}
