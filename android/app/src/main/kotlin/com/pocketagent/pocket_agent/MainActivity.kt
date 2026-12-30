package com.pocketagent.pocket_agent

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.provider.Settings
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.RecognitionListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import rikka.shizuku.Shizuku

class MainActivity : FlutterActivity() {
    companion object {
        @Volatile
        private var a11yListenerInstalled = false
    }

    private val channelName = "pocket_agent/accessibility"
    private var continuityLan: ContinuityLanDiscovery? = null
    private val photoPermRequestCode = 47821
    private val notifPermRequestCode = 47822
    private val batchPermRequestCode = 47823
    private val speechRequestCode = 47824
    private var pendingPhotoPermissionResult: MethodChannel.Result? = null
    private var pendingNotifPermissionResult: MethodChannel.Result? = null
    private var pendingBatchPermResult: MethodChannel.Result? = null
    private var pendingSpeechResult: MethodChannel.Result? = null

    // 挂起式「跳系统设置页申请权限」状态：开启或按返回键回到本 App 后自动结算进入下一项
    private var pendingSettingsResult: MethodChannel.Result? = null
    private var pendingSettingsCheck: (() -> Boolean)? = null
    private var leftForSettings: Boolean = false
    private var pendingSettingsStartedAt: Long = 0L
    private val permHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var permPollRunnable: Runnable? = null

    private val notifyChannelId = "pocket_agent_task"

    // ---- 专注模式（屏幕识别 → 手环答案）MethodChannel ----
    private val focusChannelName = "com.pocketagent.pocket_agent/focus_mode"
    private val screenCaptureRequestCode = 7416
    private val focusNotifPermRequestCode = 7418
    private val focusIslandTestChannelId = "lightyu_island_test_v2"
    private val focusIslandTestNotificationId = 17501
    private var pendingFocusStart: MethodChannel.Result? = null
    private var pendingFocusNotifPermission: MethodChannel.Result? = null

    // ---- 深层权限（Shizuku 式 / 无线调试）MethodChannel ----
    private var pendingShizukuPermission: MethodChannel.Result? = null
    private val shizukuPermListener = Shizuku.OnRequestPermissionResultListener { requestCode, grantResult ->
        if (requestCode == ShizukuSupport.REQUEST_CODE) {
            completeShizukuPermission(grantResult == PackageManager.PERMISSION_GRANTED)
        }
    }

    private fun completeShizukuPermission(granted: Boolean) {
        val pending = pendingShizukuPermission ?: return
        pendingShizukuPermission = null
        pending.success(granted)
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        // 注册 Shizuku 授权结果监听（授权弹窗关闭后回调）
        try {
            Shizuku.addRequestPermissionResultListener(shizukuPermListener)
        } catch (_: Throwable) {
        }
        // Keep the watch control channel available while focus mode is idle.
        try {
            WatchFocusBridge.start(applicationContext)
        } catch (_: Exception) {
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == ShizukuSupport.REQUEST_CODE) {
            completeShizukuPermission(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            return
        }
        if (requestCode == focusNotifPermRequestCode) {
            val pending = pendingFocusNotifPermission
            pendingFocusNotifPermission = null
            pending?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            return
        }
        if (requestCode == photoPermRequestCode) {
            val pending = pendingPhotoPermissionResult
            pendingPhotoPermissionResult = null
            pending?.success(hasPhotoPermission())
        } else if (requestCode == notifPermRequestCode) {
            val pending = pendingNotifPermissionResult
            pendingNotifPermissionResult = null
            pending?.success(notificationsGranted())
        } else if (requestCode == batchPermRequestCode) {
            val pending = pendingBatchPermResult
            pendingBatchPermResult = null
            permHandler.postDelayed({ pending?.success(buildPermissionMap()) }, 250)
        }
    }

    private var cancelVoice: (() -> Unit)? = null

    private fun listenWithSystemService(intent: Intent) {
        val recognizer = SpeechRecognizer.createSpeechRecognizer(this)
        var dialog: android.app.AlertDialog? = null
        var timeout: Runnable? = null
        var finished = false
        fun finishVoice(status: String, text: String = "", error: String = "") {
            if (finished) return
            finished = true
            cancelVoice = null
            timeout?.let { permHandler.removeCallbacks(it) }
            val reply = pendingSpeechResult
            pendingSpeechResult = null
            runCatching { recognizer.cancel() }
            runCatching { recognizer.destroy() }
            dialog?.dismiss()
            reply?.success(mapOf("status" to status, "text" to text, "error" to error))
        }
        cancelVoice = { finishVoice("cancelled") }
        try {
            fun armTimeout(delayMs: Long, message: String) {
                timeout?.let { permHandler.removeCallbacks(it) }
                if (finished) return
                val callback = Runnable { finishVoice("unavailable", error = message) }
                timeout = callback
                permHandler.postDelayed(callback, delayMs)
            }
            val listener = object : RecognitionListener {
                override fun onReadyForSpeech(params: android.os.Bundle?) {
                    armTimeout(30000, "识别超时")
                    dialog?.setMessage("请说话，识别结果只写入草稿。")
                }
                override fun onBeginningOfSpeech() {
                    armTimeout(30000, "识别超时")
                }
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() { dialog?.setMessage("正在识别…") }
                override fun onPartialResults(partialResults: android.os.Bundle?) {}
                override fun onEvent(eventType: Int, params: android.os.Bundle?) {}
                override fun onError(error: Int) {
                    if (error == SpeechRecognizer.ERROR_NO_MATCH ||
                        error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) finishVoice("empty")
                    else finishVoice("unavailable", error = "系统语音服务错误 $error")
                }
                override fun onResults(results: android.os.Bundle?) {
                    val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?.firstOrNull()?.trim().orEmpty()
                    finishVoice(if (text.isEmpty()) "empty" else "ok", text)
                }
            }
            dialog = android.app.AlertDialog.Builder(this)
                .setTitle("语音输入").setMessage("正在启动系统语音服务…")
                .setNegativeButton("取消") { _, _ -> finishVoice("cancelled") }
                .setOnCancelListener { finishVoice("cancelled") }.show()
            armTimeout(8000, "系统语音服务未响应")
            recognizer.setRecognitionListener(listener)
            recognizer.startListening(intent)
        } catch (_: Exception) {
            finishVoice("unavailable", error = "无法启动系统语音服务")
        }
    }

    override fun onPause() {
        continuityLan?.stopAll()
        cancelVoice?.invoke()
        if (pendingSettingsResult != null) leftForSettings = true
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        // 回到 App 时兜底：若用户开着「手表鼠标」但服务被系统重启过，这里补一次恢复
        try { WatchMouse.onServiceReady(this) } catch (_: Exception) {}
        // 回到 App 就注册小米手环互联桥（幂等）：手环快应用主动连过来时手机端要有人监听，
        // 不能等用户先打开「手表鼠标」开关才监听，否则手环端一直「等待手机」。
        try { WatchBandBridge.start(this) } catch (_: Exception) {}
        // 回到前台唤醒一次手环桥轮询，及时接收手环发起的开启/关闭专注模式指令
        try { WatchFocusBridge.refresh() } catch (_: Exception) {}
        // 回到前台立即把无障碍真实状态推给 Flutter，避免从系统设置返回时页面停留在旧状态
        pushAccessibilityState()
        // 用户从系统设置页返回：延迟 500ms 结算当前权限项，自动继续队列下一项（无论该项是否开启都不死卡）
        if (pendingSettingsResult != null && leftForSettings) {
            permHandler.postDelayed({ completePendingSettingsNow() }, 500)
        }
    }

    /**
     * 手环快应用的互联依赖本机「小米运动健康」：已安装就直接打开它；没装就跳应用商店的安装页。
     * 返回给 Flutter 显示的提示文案。
     */
    private fun openMiHealthInstall(): String {
        for (p in listOf("com.mi.health", "com.xiaomi.wearable")) {
            try {
                val it = packageManager.getLaunchIntentForPackage(p)
                if (it != null) {
                    it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(it)
                    return "已打开小米运动健康：请确认手环已连接，再回到 Lumo 看状态"
                }
            } catch (_: Exception) {}
        }
        for (u in listOf(
            "market://details?id=com.mi.health",
            "https://app.mi.com/details?id=com.mi.health",
        )) {
            try {
                val intent = Intent(Intent.ACTION_VIEW, android.net.Uri.parse(u))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return "本机未安装小米运动健康，已跳转应用商店安装页"
            } catch (_: Exception) {}
        }
        return "请在手机应用商店搜索并安装「小米运动健康」，登录后连接手环"
    }

    private fun pushAccessibilityState() {
        try {
            val snapshot = PocketAccessibilityService.stateSnapshot(this)
            TaskRuntime.methodChannel?.invokeMethod("onAccessibilityState", snapshot)
        } catch (_: Exception) {}
    }

    private fun completePendingSettingsNow() {
        val r = pendingSettingsResult ?: return
        pendingSettingsResult = null
        pendingSettingsCheck = null
        permPollRunnable?.let { permHandler.removeCallbacks(it) }
        permPollRunnable = null
        try { r.success(buildPermissionMap()) } catch (_: Exception) {}
    }

    private fun launchSettingsForResult(
        result: MethodChannel.Result,
        check: () -> Boolean,
        intentBuilder: () -> Intent
    ) {
        if (pendingSettingsResult != null) completePendingSettingsNow()
        if (check()) {
            result.success(buildPermissionMap())
            return
        }
        pendingSettingsResult = result
        pendingSettingsCheck = check
        leftForSettings = false
        pendingSettingsStartedAt = System.currentTimeMillis()
        val poller = object : Runnable {
            override fun run() {
                if (pendingSettingsResult == null) return
                val okNow = try { check() } catch (_: Exception) { false }
                val elapsed = System.currentTimeMillis() - pendingSettingsStartedAt
                if (okNow || elapsed > 40000L) {
                    completePendingSettingsNow()
                    return
                }
                permHandler.postDelayed(this, 900)
            }
        }
        permPollRunnable = poller
        permHandler.postDelayed(poller, 900)
        try {
            startActivity(intentBuilder())
        } catch (_: Exception) {
            completePendingSettingsNow()
        }
    }

    private fun isBatteryIgnored(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= 23) {
                val pm = getSystemService(android.os.PowerManager::class.java)
                pm?.isIgnoringBatteryOptimizations(packageName) ?: true
            } else true
        } catch (_: Exception) { true }
    }

    /** 「所有文件访问权限」（MANAGE_EXTERNAL_STORAGE）：Android 11+ 才有，低版本默认 true */
    private fun allFilesGranted(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= 30) android.os.Environment.isExternalStorageManager() else true
        } catch (_: Exception) { false }
    }

    private fun micGranted(): Boolean {
        return try {
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        } catch (_: Exception) { false }
    }

    private fun buildPermissionMap(): Map<String, Any> {
        val batteryOk = isBatteryIgnored()
        val a11yState = PocketAccessibilityService.stateSnapshot(this)
        val a11y = a11yState["enabled"] == true
        val photos = hasPhotoPermission()
        val notif = notificationsGranted()
        val overlay = OverlayController.canDraw(this)
        return mapOf(
            "supported" to true,
            "accessibility" to a11y,
            "accessibilityRunning" to (a11yState["running"] == true),
            "accessibilitySeq" to (a11yState["seq"] ?: 0L),
            "photos" to photos,
            "notifications" to notif,
            "overlay" to overlay,
            "battery" to batteryOk,
            "allFiles" to allFilesGranted(),
            "microphone" to micGranted(),
            "versionCode" to try {
                @Suppress("DEPRECATION")
                (packageManager.getPackageInfo(packageName, 0).versionCode.toLong())
            } catch (_: Exception) { 0L },
            "allGranted" to (a11y && photos && notif && overlay && batteryOk)
        )
    }

    override fun onDestroy() {
        continuityLan?.stopAll()
        cancelVoice?.invoke()
        try {
            Shizuku.removeRequestPermissionResultListener(shizukuPermListener)
        } catch (_: Throwable) {
        }
        // 不在 Activity onDestroy 中清空 TaskRuntime.methodChannel：
        // Activity 重建时引擎可能仍在运行，进程退出时静态对象随之销毁。
        super.onDestroy()
    }

    /**
     * 支持从 adb / 快捷方式 / 自动化启动手表鼠标：
     *   adb shell am start -n com.pocketagent.pocket_agent/.MainActivity --ez wm_start true
     *   adb shell am start -n com.pocketagent.pocket_agent/.MainActivity --ez wm_stop true
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleWatchMouseIntent(intent)
    }

    private fun handleWatchMouseIntent(intent: Intent?) {
        if (intent == null) return
        if (intent.getBooleanExtra("wm_start", false)) {
            WatchMouse.start(this)
        } else if (intent.getBooleanExtra("wm_stop", false)) {
            WatchMouse.stop()
        }
        val islandPreview = intent.getStringExtra("island_preview")
        if (intent.getBooleanExtra("load_prompt_file", false)) {
            intent.removeExtra("load_prompt_file")
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                try {
                    val dir = applicationContext.getExternalFilesDir(null)
                    val f = java.io.File(dir, "agent_prompt.txt")
                    if (f.exists()) {
                        val text = f.readText(Charsets.UTF_8).trim()
                        if (text.isNotEmpty()) {
                            TaskRuntime.emit(mapOf("type" to "autoPrompt", "text" to text))
                        }
                    }
                } catch (_: Exception) {
                }
            }, 900L)
        }
        if (!islandPreview.isNullOrEmpty()) {
            // 支持 adb 精确触发预览（无需坐标点击底部菜单）：
            //   adb shell am start -n com.pocketagent.pocket_agent/.MainActivity --es island_preview compact
            //   可选值：auto / compact / result（智能路由）| native（强制原生超级岛测试）| hide（全部收起）
            intent.removeExtra("island_preview")
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                try {
                    when (islandPreview) {
                        "hide" -> OverlayController.hide(this)
                        else -> OverlayController.showPreview(this, islandPreview)
                    }
                } catch (_: Exception) {
                }
            }, 700L)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        continuityLan = ContinuityLanDiscovery(applicationContext).also {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pocket_agent/continuity_lan")
                .setMethodCallHandler(it)
        }
        handleWatchMouseIntent(intent)
        val mc = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        TaskRuntime.methodChannel = mc
        TaskNotifier.ensureChannels(this)
        if (!a11yListenerInstalled) {
            a11yListenerInstalled = true
            PocketAccessibilityService.addStateListener { snapshot ->
                permHandler.post {
                    try { TaskRuntime.methodChannel?.invokeMethod("onAccessibilityState", snapshot) } catch (_: Exception) {}
                }
            }
        }
        mc
            .setMethodCallHandler { call, result ->
                val svc = PocketAccessibilityService.instance
                try {
                    when (call.method) {
                        "status" -> {
                            result.success(PocketAccessibilityService.stateSnapshot(this))
                        }
                        "qaKeepScreenOn" -> {
                            if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE == 0 ||
                                !packageName.endsWith(".debug")) {
                                result.success(false)
                            } else {
                                val enabled = call.argument<Boolean>("enabled") == true
                                if (enabled) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                                else window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                                result.success(true)
                            }
                        }
                        "disableOwnAccessibility" -> {
                            // The OS can only revoke this process's own service.
                            if (svc == null) {
                                result.success(false)
                            } else {
                                FocusCaptureService.accessibilityLost()
                                svc.disableSelf()
                                result.success(true)
                            }
                        }
                        // 系统权限状态（无障碍 + 悬浮窗 + 通知 + 相册 + 电池优化白名单）
                        "permissionStatus" -> {
                            result.success(buildPermissionMap())
                        }
                        // 一次批量申请所有缺失的运行时权限（系统会连续依次弹通知、相册授权框）
                        "requestAllRuntimePermissions" -> {
                            val needed = ArrayList<String>()
                            if (Build.VERSION.SDK_INT >= 33 &&
                                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                            ) {
                                needed.add(Manifest.permission.POST_NOTIFICATIONS)
                            }
                            if (!hasPhotoPermission()) {
                                for (p in photoPermissions()) {
                                    if (checkSelfPermission(p) != PackageManager.PERMISSION_GRANTED) needed.add(p)
                                }
                            }
                            if (needed.isEmpty()) {
                                result.success(buildPermissionMap())
                            } else {
                                pendingBatchPermResult?.let {
                                    pendingBatchPermResult = null
                                    it.success(buildPermissionMap())
                                }
                                pendingBatchPermResult = result
                                try {
                                    requestPermissions(needed.toTypedArray(), batchPermRequestCode)
                                } catch (_: Exception) {
                                    pendingBatchPermResult = null
                                    result.success(buildPermissionMap())
                                }
                            }
                        }
                        // 挂起式悬浮窗权限申请：跳系统设置后返回本 App 自动回传最新权限状态
                        "requestOverlayPermissionAwait" -> {
                            launchSettingsForResult(
                                result,
                                { OverlayController.canDraw(this) },
                                {
                                    Intent(
                                        Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                        android.net.Uri.parse("package:$packageName")
                                    )
                                }
                            )
                        }
                        // 电池优化白名单：优先弹系统「允许后台运行」确认框（无需找设置列表）
                        "requestBatteryOptimization" -> {
                            launchSettingsForResult(
                                result,
                                { isBatteryIgnored() },
                                {
                                    try {
                                        Intent(
                                            Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                            android.net.Uri.parse("package:$packageName")
                                        )
                                    } catch (_: Exception) {
                                        Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                                    }
                                }
                            )
                        }
                        // 挂起式无障碍设置跳转（从 Activity 启动不加 NEW_TASK，用户按返回键直接回本 App）
                        "openAccessibilitySettingsAwait" -> {
                            launchSettingsForResult(
                                result,
                                { isAccessibilityServiceEnabled() },
                                { Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS) }
                            )
                        }
                        // 「所有文件访问权限」挂起式申请：Android 11+ 跳应用专属所有文件访问页，返回后自动回传
                        "requestAllFilesAccessAwait" -> {
                            if (Build.VERSION.SDK_INT < 30) {
                                result.success(buildPermissionMap())
                            } else {
                                launchSettingsForResult(
                                    result,
                                    { allFilesGranted() },
                                    {
                                        try {
                                            Intent(
                                                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                                android.net.Uri.parse("package:$packageName")
                                            )
                                        } catch (_: Exception) {
                                            Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                                        }
                                    }
                                )
                            }
                        }
                        // 麦克风运行时权限（语音输入），复用批量运行时权限回调刷新整张权限表
                        "requestMicPermission" -> {
                            if (micGranted()) {
                                result.success(buildPermissionMap())
                            } else {
                                pendingBatchPermResult?.let {
                                    pendingBatchPermResult = null
                                    it.success(buildPermissionMap())
                                }
                                pendingBatchPermResult = result
                                try {
                                    requestPermissions(
                                        arrayOf(Manifest.permission.RECORD_AUDIO),
                                        batchPermRequestCode
                                    )
                                } catch (_: Exception) {
                                    pendingBatchPermResult = null
                                    result.success(buildPermissionMap())
                                }
                            }
                        }
                        // Visible system recognizer; the Flutter UI explains that the provider may process audio remotely.
                        "hasSpeechActivity" -> result.success(
                            Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                                .resolveActivity(packageManager) != null ||
                                SpeechRecognizer.isRecognitionAvailable(this)
                        )
                        "recognizeSpeech" -> {
                            if (!micGranted()) {
                                result.success(mapOf("status" to "permission_required"))
                            } else if (pendingSpeechResult != null) {
                                result.success(mapOf("status" to "busy"))
                            } else {
                                val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                                    putExtra(
                                        RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                                        RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
                                    )
                                    putExtra(RecognizerIntent.EXTRA_LANGUAGE, java.util.Locale.getDefault().toLanguageTag())
                                    putExtra(RecognizerIntent.EXTRA_PROMPT, "开始语音输入")
                                    putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                                }
                                try {
                                    pendingSpeechResult = result
                                    if (intent.resolveActivity(packageManager) != null) {
                                        startActivityForResult(intent, speechRequestCode)
                                    } else {
                                        listenWithSystemService(intent)
                                    }
                                } catch (e: Exception) {
                                    pendingSpeechResult = null
                                    result.success(
                                        mapOf(
                                            "status" to "unavailable",
                                            "error" to (e.message ?: "系统识别服务不可用")
                                        )
                                    )
                                }
                            }
                        }
                        // 应用详情设置页（处理权限被拒/荣耀「受限设置」右上角⋮允许受限设置）
                        "openAppDetailsSettings" -> {
                            launchSettingsForResult(
                                result,
                                { false },
                                {
                                    Intent(
                                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                        android.net.Uri.parse("package:$packageName")
                                    )
                                }
                            )
                        }
                        // 应用预解析（不启动应用）：给跳转守卫精确判断包名/歧义候选
                        "resolveApp" -> {
                            val q = call.argument<String>("app") ?: ""
                            val allowSelf = call.argument<Boolean>("allowSelf") ?: false
                            result.success(resolveLaunchApp(packageManager, packageName, q, allowSelf))
                        }
                        // 当前前台与最近外部应用（识别「发截图给他那个 App」）
                        "foregroundApp" -> {
                            val cur = try {
                                svc?.rootInActiveWindow?.packageName?.toString()
                            } catch (_: Exception) { null }
                            if (!cur.isNullOrEmpty()) PocketAccessibilityService.noteExternalPkg(packageManager, cur, packageName)
                            result.success(foregroundInfoJson(packageManager, packageName, cur))
                        }
                        // Android Keystore 加解密（不依赖无障碍服务）
                        "encryptSecret" -> {
                            val text = call.argument<String>("text") ?: ""
                            result.success(KeyStoreCrypto.encrypt(text))
                        }
                        "decryptSecret" -> {
                            val text = call.argument<String>("text") ?: ""
                            result.success(KeyStoreCrypto.decrypt(text))
                        }
                        // 剪贴板读写（不依赖无障碍服务；WorkBuddy 外脑复制全文等场景使用）
                        "getClipboard" -> {
                            try {
                                val cm = getSystemService(android.content.Context.CLIPBOARD_SERVICE)
                                    as android.content.ClipboardManager
                                val clip = cm.primaryClip
                                val txt = if (clip != null && clip.itemCount > 0) {
                                    clip.getItemAt(0)?.coerceToText(this)?.toString() ?: ""
                                } else ""
                                result.success(
                                    org.json.JSONObject().put("ok", true).put("text", txt).toString()
                                )
                            } catch (e: Exception) {
                                result.success(
                                    org.json.JSONObject().put("ok", false).put("text", "")
                                        .put("error", e.message ?: "").toString()
                                )
                            }
                        }
                        "writeAppFile" -> {
                            try {
                                val rawName = call.argument<String>("name") ?: "debug.json"
                                val name = rawName.replace("/", "_").replace("\\", "_")
                                val content = call.argument<String>("content") ?: ""
                                val dir = getExternalFilesDir(null) ?: filesDir
                                val f = java.io.File(dir, name)
                                f.writeText(content, Charsets.UTF_8)
                                result.success(
                                    org.json.JSONObject().put("ok", true)
                                        .put("path", f.absolutePath).toString()
                                )
                            } catch (e: Exception) {
                                result.success(
                                    org.json.JSONObject().put("ok", false)
                                        .put("error", e.message ?: "").toString()
                                )
                            }
                        }
                        "setClipboard" -> {
                            try {
                                val text = call.argument<String>("text") ?: ""
                                val cm = getSystemService(android.content.Context.CLIPBOARD_SERVICE)
                                    as android.content.ClipboardManager
                                cm.setPrimaryClip(
                                    android.content.ClipData.newPlainText("pocket_agent", text)
                                )
                                result.success(org.json.JSONObject().put("ok", true).toString())
                            } catch (e: Exception) {
                                result.success(
                                    org.json.JSONObject().put("ok", false)
                                        .put("error", e.message ?: "").toString()
                                )
                            }
                        }
                        // 悬浮窗权限与悬浮控制胶囊
                        "overlayPermission" -> {
                            result.success(OverlayController.canDraw(this))
                        }
                        "setTaskMiniWindowEnabled" -> {
                            val enabled = call.argument<Boolean>("enabled") ?: false
                            TaskRuntime.taskMiniWindowEnabled = enabled
                            if (!enabled) {
                                TaskMiniWindow.hide(this)
                                result.success(true)
                            } else if (TaskControlService.instance != null) {
                                val shown = TaskMiniWindow.showOrUpdate(
                                    this,
                                    TaskRuntime.lastStepText,
                                    TaskRuntime.isPaused,
                                )
                                result.success(shown)
                            } else {
                                result.success(true)
                            }
                        }
                        "requestOverlayPermission" -> {
                            try {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                    android.net.Uri.parse("package:$packageName")
                                )
                                startActivity(intent)
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                        "hyperIslandStatus" -> {
                            Thread {
                                val st = HyperIsland.statusMap(applicationContext)
                                runOnUiThread { result.success(st) }
                            }.start()
                        }
                        "setNativeIslandEnabled" -> {
                            val en = call.argument<Boolean>("enabled") ?: true
                            HyperIsland.setNativePreferred(this, en)
                            if (!en) HyperIsland.cancel(this)
                            result.success(true)
                        }
                        "previewHyperIsland" -> {
                            val mode = call.argument<String>("mode") ?: "auto"
                            Thread {
                                val st = HyperIsland.previewNative(this@MainActivity, mode)
                                runOnUiThread { result.success(st) }
                            }.start()
                        }
                        "openAppNotificationSettings" -> {
                            result.success(HyperIsland.openAppNotificationSettings(this))
                        }
                        "showTaskOverlay", "updateTaskOverlay" -> {
                            val text = call.argument<String>("text") ?: "任务运行中"
                            val paused = call.argument<Boolean>("paused") ?: false
                            val detail = call.argument<String>("detail")
                            if (call.method == "showTaskOverlay") {
                                TaskRuntime.currentToken = call.argument<String>("token") ?: ""
                                HyperIsland.taskEnabled = true
                                HyperIsland.cancel(this)
                            }
                            if (TaskRuntime.currentToken.isNotEmpty()) {
                                TaskRuntime.lastStepText = text
                                TaskRuntime.isPaused = paused
                                TaskNotifier.updateRunningNotification(this,detail?.takeIf { it.isNotBlank() } ?: text,paused)
                            }
                            result.success(true)
                        }
                        "hideTaskOverlay" -> {
                            OverlayController.hide(this)
                            result.success(true)
                        }
                        "showIslandResult" -> {
                            val text = call.argument<String>("text") ?: ""
                            val phase = call.argument<String>("phase") ?: "done"
                            val title = call.argument<String>("title")
                            OverlayController.showResult(this, text, phase, title)
                            result.success(true)
                        }
                        "previewIsland" -> {
                            val mode = call.argument<String>("mode") ?: "auto"
                            OverlayController.showPreview(this, mode)
                            result.success(true)
                        }
                        // 前台保活服务与运行状态通知
                        "startTaskService" -> {
                            val token = call.argument<String>("token") ?: ""
                            val text = call.argument<String>("text") ?: "任务运行中"
                            val overlay = call.argument<Boolean>("overlay") ?: false
                            val miniWindow = call.argument<Boolean>("miniWindow") ?: false
                            TaskRuntime.keepOverlayOnStop = false
                            TaskRuntime.currentToken = token
                            TaskRuntime.isPaused = false
                            TaskRuntime.taskMiniWindowEnabled = miniWindow
                            try {
                                val intent = Intent(this, TaskControlService::class.java).apply {
                                    action = TaskControlService.ACTION_START
                                    putExtra("token", token)
                                    putExtra("text", text)
                                    putExtra("overlay", overlay)
                                    putExtra("miniWindow", miniWindow)
                                }
                                if (Build.VERSION.SDK_INT >= 26) {
                                    startForegroundService(intent)
                                } else {
                                    startService(intent)
                                }
                                result.success(true)
                            } catch (e: Exception) {
                                result.success(false)
                            }
                        }
                        "updateTaskService" -> {
                            val text = call.argument<String>("text") ?: "任务运行中"
                            val paused = call.argument<Boolean>("paused") ?: false
                            val overlay = call.argument<Boolean>("overlay") ?: false
                            TaskRuntime.lastStepText = text
                            TaskRuntime.isPaused = paused
                            HyperIsland.taskEnabled = overlay
                            TaskNotifier.updateRunningNotification(this, text, paused)

                            result.success(true)
                        }
                        "stopTaskService" -> {
                            val keepOverlay = call.argument<Boolean>("keepOverlay") ?: false
                            TaskRuntime.keepOverlayOnStop = keepOverlay
                            HyperIsland.taskEnabled = false
                            getSystemService(android.app.NotificationManager::class.java)?.cancel(TaskNotifier.RUNNING_NOTIF_ID)
                            TaskMiniWindow.hide(this)
                            try {
                                stopService(Intent(this, TaskControlService::class.java))
                            } catch (_: Exception) {
                            }
                            if (!keepOverlay) OverlayController.hide(this)
                            TaskRuntime.currentToken = ""
                            TaskRuntime.isPaused = false
                            TaskRuntime.taskMiniWindowEnabled = false
                            TaskRuntime.pendingApprovalId = ""
                            TaskRuntime.pendingApprovalText = ""
                            result.success(true)
                        }
                        // 可交互审批通知（通知栏直接点允许/拒绝）
                        "notifyApproval" -> {
                            val approvalId = call.argument<String>("approvalId") ?: ""
                            val title = call.argument<String>("title") ?: "需要你的确认"
                            val body = call.argument<String>("body") ?: ""
                            val token = call.argument<String>("token") ?: ""
                            val allowTurn = call.argument<Boolean>("allowTurn") ?: false
                            result.success(
                                TaskNotifier.showApproval(
                                    this, approvalId, title, body, token, allowTurn
                                )
                            )
                        }
                        "cancelApprovalNotify" -> {
                            val approvalId = call.argument<String>("approvalId") ?: ""
                            TaskNotifier.cancelApproval(this, approvalId)
                            result.success(true)
                        }
                        // 弹出系统相册权限授权框（Android 运行时权限）
                        "requestPhotos" -> {
                            if (hasPhotoPermission()) {
                                result.success(true)
                            } else {
                                pendingPhotoPermissionResult = result
                                requestPermissions(photoPermissions(), photoPermRequestCode)
                            }
                        }
                        // 弹出系统通知权限授权框（Android 13+ 需要 POST_NOTIFICATIONS）
                        "requestNotifications" -> {
                            if (Build.VERSION.SDK_INT >= 33 &&
                                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                            ) {
                                pendingNotifPermissionResult = result
                                requestPermissions(
                                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                    notifPermRequestCode
                                )
                            } else {
                                result.success(notificationsGranted())
                            }
                        }
                        // 发一条本地通知（助手回复完成 / 需要用户确认时）
                        "notify" -> {
                            val title = call.argument<String>("title") ?: "随身智能体"
                            val body = call.argument<String>("body") ?: ""
                            val id = call.argument<Number>("id")?.toInt() ?: 1001
                            result.success(showNotification(id, title, body))
                        }
                        "cancelAll" -> {
                            // 只清普通提醒，保留前台服务运行通知(4201)与正在等待按钮点击的审批通知
                            val nm = getSystemService(NotificationManager::class.java)
                            nm.cancel(1001)
                            nm.cancel(1002)
                            result.success(true)
                        }
                        "setPaused" -> {
                            val p = call.argument<Boolean>("paused") ?: false
                            TaskRuntime.isPaused = p
                            val txt = TaskRuntime.lastStepText
                            if (TaskRuntime.currentToken.isNotEmpty()) {
                                TaskNotifier.updateRunningNotification(
                                    this,
                                    if (p) "已暂停：$txt" else txt,
                                    p
                                )
                            }

                            result.success(true)
                        }
                        "openSettings" -> {
                            val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                            startActivity(intent)
                            result.success(true)
                        }
                        // 手表鼠标（腕上触控板）：无障碍悬浮光标 + 局域网 HTTP 控制
                        "watchMouseStart" -> result.success(WatchMouse.start(this))
                        "watchMouseStop" -> {
                            WatchMouse.stop()
                            result.success(WatchMouse.status())
                        }
                        "watchMouseStatus" -> result.success(WatchMouse.status())
                        "astroMouse" -> {
                            WatchFocusBridge.allowMouse(call.argument<Boolean>("enabled") == true)
                            result.success(WatchMouse.status())
                        }
                        "watchMouseVisibility" -> result.success(WatchMouse.setVisible(call.argument<Boolean>("visible") == true))
                        "appVersionName" -> result.success(packageManager.getPackageInfo(packageName, 0).versionName)
                        "watchMouseConfig" -> {
                            val size = call.argument<Number>("size_dp")?.toDouble()
                            val sp = call.argument<Number>("speed")?.toDouble()
                            result.success(WatchMouse.config(this, size, sp))
                        }
                        // 让手环直接打开「腕上鼠标」快应用（小米手环 9 Pro）
                        "watchBandOpen" -> WatchBandBridge.launchOnBand { result.success(it) }
                                "watchBandInstallGuide" -> result.success(openMiHealthInstall())
                        // 本机 OCR：把截图/附图里的文字和行中心坐标识别出来，给不支持图片输入的纯文本模型当「文字回执」（不依赖无障碍服务）
                        "ocr" -> ScreenOcr.recognize(call.argument<String>("path")) { r -> result.success(r) }
                        else -> {
                            // 纯画面采集：无障碍未开启时，shot 走 Shizuku（shell uid）screencap，
                            // 不经过 MediaProjection、不建虚拟屏、不需要无障碍服务。
                            if (svc == null && call.method == "shot") {
                                ShizukuSupport.takeShot(this, call.argument<String>("rect")) { r ->
                                    result.success(r)
                                }
                                return@setMethodCallHandler
                            }
                            if (svc == null) {
                                result.error(
                                    "NOT_RUNNING",
                                    "无障碍服务未开启或未连接，请到 系统设置 → 无障碍 里开启「随身智能体」",
                                    null
                                )
                                return@setMethodCallHandler
                            }
                            when (call.method) {
                                "dump" -> {
                                    val mt = (call.argument<Number>("maxText") ?: 80).toInt()
                                    val mn = (call.argument<Number>("maxNodes") ?: 120).toInt()
                                    result.success(svc.dumpScreen(mt, mn))
                                }
                                "shot" -> svc.takeShot(call.argument<String>("rect")) { r -> result.success(r) }
                                "tap" -> {
                                    val x = (call.argument<Number>("x") ?: 0).toFloat()
                                    val y = (call.argument<Number>("y") ?: 0).toFloat()
                                    svc.tapAt(x, y) { r -> result.success(r) }
                                }
                                "swipe" -> {
                                    val x1 = (call.argument<Number>("x1") ?: 0).toFloat()
                                    val y1 = (call.argument<Number>("y1") ?: 0).toFloat()
                                    val x2 = (call.argument<Number>("x2") ?: 0).toFloat()
                                    val y2 = (call.argument<Number>("y2") ?: 0).toFloat()
                                    val d = (call.argument<Number>("duration_ms") ?: 300).toLong()
                                    svc.swipe(x1, y1, x2, y2, d) { r -> result.success(r) }
                                }
                                "press" -> {
                                    val x = (call.argument<Number>("x") ?: 0).toFloat()
                                    val y = (call.argument<Number>("y") ?: 0).toFloat()
                                    val d = (call.argument<Number>("duration_ms") ?: 600).toLong()
                                    svc.press(x, y, d) { r -> result.success(r) }
                                }
                                "keyEvent" -> {
                                    val name = call.argument<String>("name") ?: ""
                                    result.success(svc.key(name))
                                }
                                "tapText" -> {
                                    val keyword = call.argument<String>("text") ?: ""
                                    val exact = call.argument<Boolean>("exact") ?: false
                                    result.success(svc.tapText(keyword, exact))
                                }
                                "inputText" -> {
                                    val text = call.argument<String>("text") ?: ""
                                    result.success(svc.inputText(text))
                                }
                                "pasteClipboard" -> result.success(svc.pasteClipboard())
                                "clearInputText" -> result.success(svc.clearInputText())
                                "globalAction" -> {
                                    val action = call.argument<String>("action") ?: ""
                                    result.success(svc.globalAction(action))
                                }
                                "openApp" -> {
                                    val query = call.argument<String>("app") ?: ""
                                    val noReset = call.argument<Boolean>("noReset") ?: false
                                    val allowSelf = call.argument<Boolean>("allowSelf") ?: true
                                    result.success(svc.openApp(query, noReset, allowSelf))
                                }
                                "targetInfo" -> {
                                    val x = call.argument<Number>("x")?.toDouble()
                                    val y = call.argument<Number>("y")?.toDouble()
                                    result.success(svc.targetInfo(x, y))
                                }
                                else -> result.notImplemented()
                            }
                        }
                    }
                } catch (e: Exception) {
                    result.error("ERROR", e.message ?: "未知错误", null)
                }
            }

        // 专注模式通道（识题 → AstroBox → 手环）
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, focusChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> requestFocusScreenCapture(result)
                    "stop" -> {
                        stopService(Intent(this, FocusCaptureService::class.java))
                        result.success(null)
                    }
                    "isRunning" -> result.success(FocusCaptureService.isRunning)
                    "isPaused" -> result.success(FocusCaptureService.isPaused)
                    "deliveryStatus" -> result.success(FocusCaptureService.displayStatus())
                    "resourceStatus" -> result.success(FocusCaptureService.resourceStatus())
                    "syncEnabled" -> {
                        FocusCaptureService.setSyncEnabled(call.argument<Boolean>("enabled") == true)
                        result.success(null)
                    }
                    "bridgeStatus" -> result.success(WatchFocusBridge.diagnostics().toString())
                    "captureMode" -> result.success(FocusCaptureService.captureMode)
                    "setPreferredCaptureMode" -> {
                        val mode = if (call.argument<String>("mode") == FocusCaptureService.MODE_PROJECTION) {
                            FocusCaptureService.MODE_PROJECTION
                        } else {
                            FocusCaptureService.MODE_ACCESSIBILITY
                        }
                        getSharedPreferences("pocket_focus_prefs", Context.MODE_PRIVATE)
                            .edit().putString("preferred_capture_mode", mode).apply()
                        result.success(null)
                    }
                    "preferredCaptureMode" -> result.success(FocusCaptureService.preferredCaptureMode(this))
                    "setOverlayBlock" -> {
                        FocusCaptureService.setOverlayBlockEnabled(this, call.argument<Boolean>("enabled") == true)
                        result.success(null)
                    }
                    "probeAccessibilityRead" -> FocusCaptureService.probeAccessibilityRead { map ->
                        result.success(map)
                    }
                    "setPaused" -> result.success(FocusCaptureService.handleWatchCommand(
                        if (call.argument<Boolean>("paused") == true) "focus_pause" else "focus_resume"))
                    "getIslandStatus" -> result.success(focusIslandStatus())
                    "requestNotificationPermission" -> requestFocusNotificationPermission(result)
                    "sendIslandTest" -> {
                        try {
                            sendFocusIslandTestNotification()
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("island_test_failed", e.message, null)
                        }
                    }
                    "openNotificationSettings" -> {
                        openFocusNotificationSettings()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // 深层权限（Shizuku 式 / 无线调试）通道
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pocket_agent/shizuku")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "status" -> shizukuAsync(result) { ShizukuSupport.status(this) }
                    "requestPermission" -> {
                        if (!ShizukuSupport.isRunning()) {
                            result.success(false)
                        } else if (ShizukuSupport.isAuthorized()) {
                            result.success(true)
                        } else if (pendingShizukuPermission != null) {
                            result.error("shizuku_busy", "授权弹窗正在进行，请稍候", null)
                        } else {
                            pendingShizukuPermission = result
                            try {
                                Shizuku.requestPermission(ShizukuSupport.REQUEST_CODE)
                            } catch (t: Throwable) {
                                pendingShizukuPermission = null
                                result.error("shizuku_request_failed", t.message ?: "无法发起授权", null)
                            }
                        }
                    }
                    "openWirelessDebugging" -> result.success(ShizukuSupport.openWirelessDebugging(this))
                    "openShizuku" -> result.success(ShizukuSupport.openShizukuOrDownload(this))
                    "selfTest" -> shizukuAsync(result) { ShizukuSupport.selfTest() }
                    "enableAccessibility" -> shizukuAsync(result) { ShizukuSupport.enableAccessibility() }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "pocket_agent/continuity_identity",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "currentDeviceId" -> try {
                    result.success(ContinuityDeviceIdentity.current(applicationContext))
                } catch (_: Exception) {
                    result.error(
                        "continuity_identity_failed",
                        "无法读取或保存本机交接标识",
                        null,
                    )
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "pocket_agent/capsule_crypto",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            flutterEngine.dartExecutor.binaryMessenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler { call, result ->
            val passphrase = call.argument<String>("passphrase")
            try {
                when (call.method) {
                    "encrypt" -> {
                        val plaintext = call.argument<String>("plaintext")
                        if (passphrase == null || plaintext == null) {
                            result.error("capsule_input", "胶囊输入无效", null)
                        } else {
                            result.success(CapsuleCrypto.encrypt(plaintext, passphrase))
                        }
                    }
                    "decrypt" -> {
                        val ciphertext = call.argument<String>("ciphertext")
                        if (passphrase == null || ciphertext == null) {
                            result.error("capsule_input", "胶囊输入无效", null)
                        } else {
                            result.success(CapsuleCrypto.decrypt(ciphertext, passphrase))
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("capsule_crypto", "胶囊加密、解密或认证失败", null)
            }
        }
    }

    /** 在后台线程执行 Shizuku shell 操作，再回主线程返回结果。 */
    private fun shizukuAsync(result: MethodChannel.Result, block: () -> Any?) {
        Thread {
            val out: Any? = try {
                block()
            } catch (t: Throwable) {
                mapOf("ok" to false, "error" to (t.message ?: t.javaClass.simpleName))
            }
            permHandler.post { result.success(out) }
        }.start()
    }

    private fun focusIslandStatus(): Map<String, Any> {
        val protocolVersion = try {
            Settings.System.getInt(contentResolver, "notification_focus_protocol", 0)
        } catch (_: Exception) {
            0
        }
        val focusPermission = try {
            val extras = android.os.Bundle().apply { putString("package", packageName) }
            contentResolver.call(
                android.net.Uri.parse("content://miui.statusbar.notification.public"),
                "canShowFocus",
                null,
                extras,
            )?.getBoolean("canShowFocus", false) ?: false
        } catch (_: Exception) {
            false
        }
        val notificationsEnabled = try {
            getSystemService(android.app.NotificationManager::class.java).areNotificationsEnabled()
        } catch (_: Exception) {
            false
        }
        val runtimePermissionGranted = Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        return mapOf(
            "protocolVersion" to protocolVersion,
            "islandSupported" to (protocolVersion >= 3),
            "focusPermission" to focusPermission,
            "notificationsEnabled" to notificationsEnabled,
            "runtimePermissionGranted" to runtimePermissionGranted,
        )
    }

    private fun requestFocusNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        if (pendingFocusNotifPermission != null) {
            result.error("notification_permission_busy", "通知权限流程正在进行", null)
            return
        }
        pendingFocusNotifPermission = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), focusNotifPermRequestCode)
    }

    private fun openFocusNotificationSettings() {
        val intent = if (Build.VERSION.SDK_INT >= 26) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, android.net.Uri.parse("package:$packageName"))
        }
        startActivity(intent)
    }

    private fun sendFocusIslandTestNotification() {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                focusIslandTestChannelId,
                "专注模式诊断",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "用户手动触发的短时超级岛兼容性检查"
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            }
            manager.createNotificationChannel(channel)
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, focusIslandTestChannelId)
        } else {
            Notification.Builder(this)
        }
        val notificationBuilder = builder
            .setSmallIcon(android.R.drawable.ic_menu_info_details)
            .setContentTitle("Lumo 灵动岛测试")
            .setContentText("测试状态持续 60 秒")
            .setCategory(Notification.CATEGORY_SERVICE)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setPriority(Notification.PRIORITY_LOW)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            notificationBuilder.setTimeoutAfter(60_000L)
        }
        val notification = notificationBuilder.build()
        HyperIslandNotification.attach(
            this,
            notification,
            frontTitle = "Lumo",
            title = "正在测试",
            content = "60 秒后自动结束",
            islandTimeoutSeconds = 60,
        )
        manager.notify(focusIslandTestNotificationId, notification)
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(
            { manager.cancel(focusIslandTestNotificationId) },
            60_000L,
        )
    }

    private fun requestFocusScreenCapture(result: MethodChannel.Result) {
        if (FocusCaptureService.isRunning) {
            result.success(true)
            return
        }
        if (pendingFocusStart != null) {
            result.error("focus_busy", "屏幕授权流程正在进行", null)
            return
        }
        // 读屏方式由用户在专注模式卡片里选择：accessibility = 无障碍截图（免投屏）；projection = 系统屏幕共享。
        val preferred = FocusCaptureService.preferredCaptureMode(this)
        if (preferred == FocusCaptureService.MODE_ACCESSIBILITY) {
            if (Build.VERSION.SDK_INT < 30) {
                result.error("accessibility_unavailable", "Android 10 及以下不支持无障碍截图，请改选「系统屏幕共享」", null)
                return
            }
            if (PocketAccessibilityService.instance == null) {
                result.error("accessibility_unavailable", "无障碍服务未开启：请开启 Lumo 无障碍，或改选「系统屏幕共享」", null)
                return
            }
            try {
                val serviceIntent = Intent(this, FocusCaptureService::class.java).apply {
                    action = FocusCaptureService.ACTION_START
                    putExtra(FocusCaptureService.EXTRA_CAPTURE_MODE, FocusCaptureService.MODE_ACCESSIBILITY)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    startForegroundService(serviceIntent)
                } else {
                    startService(serviceIntent)
                }
                result.success(true)
            } catch (e: Exception) {
                result.error("focus_start_failed", e.message, null)
            }
            return
        }
        // 系统屏幕共享：需要用户在弹出的系统授权框里确认（若系统提供范围选择，请选「整个屏幕」）。
        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        pendingFocusStart = result
        try {
            startActivityForResult(manager.createScreenCaptureIntent(), screenCaptureRequestCode)
        } catch (e: Exception) {
            pendingFocusStart = null
            result.error("focus_consent_failed", e.message, null)
        }
    }

    @Deprecated("Android screen capture consent uses the activity result API")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == speechRequestCode) {
            val pending = pendingSpeechResult ?: return
            pendingSpeechResult = null
            if (resultCode != Activity.RESULT_OK) {
                pending.success(mapOf("status" to "cancelled"))
                return
            }
            val text = data
                ?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                ?.firstOrNull()
                ?.trim()
                .orEmpty()
            pending.success(
                if (text.isEmpty()) mapOf("status" to "empty")
                else mapOf("status" to "ok", "text" to text)
            )
            return
        }
        if (requestCode != screenCaptureRequestCode) return

        val pending = pendingFocusStart ?: return
        pendingFocusStart = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            pending.success(false)
            return
        }
        try {
            val serviceIntent = Intent(this, FocusCaptureService::class.java).apply {
                action = FocusCaptureService.ACTION_START
                putExtra(FocusCaptureService.EXTRA_CAPTURE_MODE, FocusCaptureService.MODE_PROJECTION)
                putExtra(FocusCaptureService.EXTRA_RESULT_CODE, resultCode)
                putExtra(FocusCaptureService.EXTRA_RESULT_DATA, data)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(serviceIntent)
            } else {
                startService(serviceIntent)
            }
            pending.success(true)
        } catch (e: Exception) {
            pending.error("focus_start_failed", e.message, null)
        }
    }

    private fun isAccessibilityServiceEnabled(): Boolean =
        PocketAccessibilityService.isEnabledInSystem(this)

    private fun photoPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= 33) {
            arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }

    private fun hasPhotoPermission(): Boolean {
        return when {
            Build.VERSION.SDK_INT >= 34 ->
                checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES) == PackageManager.PERMISSION_GRANTED ||
                    checkSelfPermission("android.permission.READ_MEDIA_VISUAL_USER_SELECTED") == PackageManager.PERMISSION_GRANTED
            Build.VERSION.SDK_INT >= 33 ->
                checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES) == PackageManager.PERMISSION_GRANTED
            else ->
                checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        }
    }

    // ---------- 应用通知 ----------

    private fun notificationsGranted(): Boolean {
        val mgr = getSystemService(NotificationManager::class.java)
        if (!mgr.areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT >= 33) {
            return checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        }
        return true
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= 26) {
            val mgr = getSystemService(NotificationManager::class.java)
            if (mgr.getNotificationChannel(notifyChannelId) == null) {
                val ch = NotificationChannel(
                    notifyChannelId,
                    "任务提醒",
                    NotificationManager.IMPORTANCE_HIGH
                )
                ch.description = "助手回复完成、需要你确认工具调用时提醒"
                ch.enableVibration(true)
                mgr.createNotificationChannel(ch)
            }
        }
    }

    private fun showNotification(id: Int, title: String, body: String): Boolean {
        if (!notificationsGranted()) return false
        ensureNotificationChannel()
        val launch = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        launch.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val contentPI = PendingIntent.getActivity(this, id, launch, piFlags)

        val builder: Notification.Builder = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(this, notifyChannelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setSmallIcon(R.drawable.ic_stat_pocket)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(contentPI)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .build()
        getSystemService(NotificationManager::class.java).notify(id, notification)
        return true
    }
}
