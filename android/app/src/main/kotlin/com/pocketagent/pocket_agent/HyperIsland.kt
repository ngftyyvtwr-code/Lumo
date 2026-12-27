package com.pocketagent.pocket_agent

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import io.github.d4viddf.hyperisland_kit.HyperIslandNotification
import io.github.d4viddf.hyperisland_kit.models.ImageTextInfoLeft
import io.github.d4viddf.hyperisland_kit.models.TextInfo
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * 小米澎湃 OS 原生超级岛 / 灵动岛控制器（v1.7.5 重构版）。
 *
 * 相比 v1.7.3/1.7.4 的关键修复：
 * 1. 支持 HyperOS 3 / HyperOS 4 原生超级岛判定（hasIslandFeature || protocol >= 3）。
 * 2. 采用 HyperIsland ToolKit 标准模板生成 param_island + baseInfo（修复旧手拼模板字段不规范被 SystemUI 丢弃的问题）。
 * 3. 国行 ROM 默认存在系统级专有白名单 + XMSF 在线拦截，仅开启本地 canShowFocus 并不足以进入原生灵动岛。
 *    - 国行且开启「Shizuku 国行绕过」时：必须 Shizuku 就绪才走原生，并在投递前后短暂断/复 XMSF 网络绕过白名单。
 *    - 国行 Shizuku 未就绪时：直接走挖孔悬浮灵动岛兜底，绝不盲发原生并隐藏悬浮造成「两头空」。
 * 4. 原生异步投递若发生异常或防火墙绕过失败，自动撤销原生并补显示悬浮兜底岛。
 */
object HyperIsland {
    private const val TAG = "PocketHyperIsland"
    const val ACTION_DISMISS_ISLAND = "com.pocketagent.pocket_agent.ACTION_DISMISS_ISLAND"
    private const val PREFS = "hyper_island"
    private const val KEY_NATIVE = "native_preferred"
    private const val KEY_SHIZUKU_BYPASS = "shizuku_bypass"
    private const val NOTIF_ID = 47910
    private const val ISLAND_CHANNEL_ID = "pocket_native_island"
    private const val PIC_KEY = "pocket_icon"
    private const val PICS_BUNDLE_KEY = "miui.focus.pic_pocket_icon"
    private const val ACCENT = "#8B7CFF"

    private val workerThread = HandlerThread("PocketHyperIslandWorker").apply { start() }
    private val workerHandler = Handler(workerThread.looper)
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile private var nativeShowing: Boolean = false
    @Volatile private var lastPostError: String? = null
    @Volatile private var lastBypassUsed: Boolean = false
    @Volatile private var taskStartEpochMs: Long = 0L
    @Volatile private var lastPhase: String = ""
    @Volatile private var lastExpandSent: Boolean = false

    private var debounceRunnable: Runnable? = null
    private var restoreNetworkRunnable: Runnable? = null
    private var autoCancelRunnable: Runnable? = null
    @Volatile private var lastRequest: UpdateRequest? = null

    private data class UpdateRequest(
        val phase: String,
        val paused: Boolean,
        val text: String,
        val detail: String?,
        val resultText: String?,
        val expand: Boolean?,
        val compactOnly: Boolean = false
    )

    fun isXiaomiFamily(): Boolean {
        val brand = Build.BRAND.orEmpty()
        val manu = Build.MANUFACTURER.orEmpty()
        return brand.contains("xiaomi", true) || brand.contains("redmi", true) ||
            brand.contains("poco", true) || manu.contains("xiaomi", true) ||
            manu.contains("redmi", true) || manu.contains("poco", true)
    }

    fun hasIslandFeature(): Boolean = ShizukuIslandHelper.getProp("persist.sys.feature.island", "false")
        .equals("true", ignoreCase = true)

    fun protocol(ctx: Context): Int {
        val raw = try {
            Settings.System.getInt(ctx.contentResolver, "notification_focus_protocol", 0)
        } catch (_: Throwable) {
            0
        }
        if (raw > 0) return raw
        return if (hasIslandFeature()) 3 else 0
    }

    fun canShowFocus(ctx: Context): Boolean {
        return try {
            val uri = Uri.parse("content://miui.statusbar.notification.public")
            val extras = Bundle().apply { putString("package", ctx.packageName) }
            val res = ctx.contentResolver.call(uri, "canShowFocus", null, extras)
            res?.getBoolean("canShowFocus", false) ?: false
        } catch (_: Throwable) {
            false
        }
    }

    fun notificationsGranted(ctx: Context): Boolean {
        return try {
            androidx.core.app.NotificationManagerCompat.from(ctx).areNotificationsEnabled()
        } catch (_: Throwable) {
            false
        }
    }

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun isNativePreferred(ctx: Context): Boolean = prefs(ctx).getBoolean(KEY_NATIVE, true)

    fun setNativePreferred(ctx: Context, enabled: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_NATIVE, enabled).apply()
        if (!enabled) cancel(ctx)
    }

    fun isShizukuBypassEnabled(ctx: Context): Boolean = prefs(ctx).getBoolean(KEY_SHIZUKU_BYPASS, true)

    fun setShizukuBypassEnabled(ctx: Context, enabled: Boolean) {
        prefs(ctx).edit().putBoolean(KEY_SHIZUKU_BYPASS, enabled).apply()
        if (!enabled && nativeShowing) {
            cancel(ctx)
        }
    }

    private fun protocolLabel(ctx: Context, p: Int): String = when {
        hasIslandFeature() && p >= 3 -> "澎湃 OS $p 超级岛（HyperIsland）"
        p >= 3 -> "澎湃 OS 超级岛（协议 $p）"
        p == 2 -> "澎湃 OS 2 焦点通知（无挖孔超级岛，仅状态栏胶囊）"
        p == 1 -> "澎湃 OS 1 旧版焦点"
        else -> "未检测到澎湃焦点协议"
    }

    fun supportsNativeSuperIsland(ctx: Context): Boolean {
        return isXiaomiFamily() && (hasIslandFeature() || protocol(ctx) >= 3)
    }

    /**
     * 同步快速判断当前是否应路由到小米系统原生超级岛（供 OverlayController 决定是否收起悬浮岛）。
     */
    fun shouldRouteNative(ctx: Context): Boolean {
        val appCtx = ctx.applicationContext
        if (!isNativePreferred(appCtx)) return false
        if (!supportsNativeSuperIsland(appCtx)) return false
        if (!notificationsGranted(appCtx) || !canShowFocus(appCtx)) return false
        // 国行 ROM：XMSF/系统专有白名单默认拦截第三方岛通知，Shizuku 国行绕过开启但未就绪时不走原生，保留悬浮岛兜底
        if (ShizukuIslandHelper.isCnRom() && isShizukuBypassEnabled(appCtx) && !ShizukuIslandHelper.isReady()) {
            return false
        }
        return true
    }

    fun statusMap(ctx: Context): Map<String, Any> {
        val appCtx = ctx.applicationContext
        val p = protocol(appCtx)
        val canFocus = canShowFocus(appCtx)
        val notifOk = notificationsGranted(appCtx)
        val nativePref = isNativePreferred(appCtx)
        val isCn = ShizukuIslandHelper.isCnRom()
        val shizInstalled = ShizukuIslandHelper.isInstalled(appCtx)
        val shizRunning = ShizukuIslandHelper.isBinderRunning()
        val shizGranted = ShizukuIslandHelper.isPermissionGranted()
        val shizReady = shizRunning && shizGranted
        val bypassPref = isShizukuBypassEnabled(appCtx)
        val supports = supportsNativeSuperIsland(appCtx)
        val routeNative = shouldRouteNative(appCtx)
        val needShizuku = supports && nativePref && isCn && bypassPref && !shizReady

        val modeLabel = when {
            routeNative -> "原生超级岛（系统灵动岛）"
            !isXiaomiFamily() -> "悬浮灵动岛（非小米机型）"
            !supports -> "悬浮灵动岛（当前系统无原生挖孔超级岛）"
            !notifOk -> "悬浮灵动岛（通知权限未开启）"
            !canFocus -> "悬浮灵动岛（系统「焦点通知/超级岛」权限未开启）"
            needShizuku -> "悬浮灵动岛（国行未开启 Shizuku 绕过，防拦截兜底）"
            else -> "悬浮灵动岛"
        }

        return mapOf(
            "xiaomi" to isXiaomiFamily(),
            "protocol" to p,
            "protocolName" to protocolLabel(appCtx, p),
            "islandFeature" to hasIslandFeature(),
            "supportsNativeIsland" to supports,
            "canShowFocus" to canFocus,
            "notificationsGranted" to notifOk,
            "nativePreferred" to nativePref,
            "usingNative" to routeNative,
            "nativeShowing" to nativeShowing,
            "modeLabel" to modeLabel,
            "isCnRom" to isCn,
            "shizukuBypassEnabled" to bypassPref,
            "shizukuInstalled" to shizInstalled,
            "shizukuRunning" to shizRunning,
            "shizukuGranted" to shizGranted,
            "shizukuReady" to shizReady,
            "needShizuku" to needShizuku,
            "lastFirewallOk" to (ShizukuIslandHelper.lastFirewallOk ?: false),
            "lastBypassUsed" to lastBypassUsed,
            "lastError" to (lastPostError ?: ShizukuIslandHelper.lastError ?: "")
        )
    }

    // ---------- 对外路由入口（OverlayController 调用） ----------

    fun routeUpdate(
        ctx: Context,
        text: String,
        paused: Boolean,
        detail: String?,
        phase: String?,
        resultText: String?,
        expand: Boolean?,
        allowShow: Boolean
    ): Boolean {
        val appCtx = ctx.applicationContext
        val route = shouldRouteNative(appCtx)
        val req = UpdateRequest(phase ?: "running", paused, text, detail, resultText, expand, compactOnly = false)
        lastRequest = req
        if (!route) {
            if (nativeShowing || taskStartEpochMs != 0L) {
                cancelNativeAsync(appCtx)
            }
            return false
        }
        lastPostError = null
        scheduleUpdate(appCtx, req, immediate = false)
        return true
    }

    fun routeResult(ctx: Context, text: String, phaseArg: String, title: String?): Boolean {
        val appCtx = ctx.applicationContext
        val route = shouldRouteNative(appCtx)
        val head = if (!title.isNullOrBlank()) title else if (phaseArg == "done") "随身智能体 · 任务已完成" else "随身智能体"
        val req = UpdateRequest(phaseArg, false, head, text, text, true, compactOnly = false)
        lastRequest = req
        if (!route) {
            cancelNativeAsync(appCtx)
            return false
        }
        lastPostError = null
        scheduleUpdate(appCtx, req, immediate = true, cancelBeforePost = true, autoDismissMs = 18_000L)
        return true
    }

    fun cancel(ctx: Context) {
        cancelNativeAsync(ctx.applicationContext)
        taskStartEpochMs = 0L
        lastPhase = ""
    }

    private fun cancelNativeAsync(appCtx: Context) {
        nativeShowing = false
        debounceRunnable?.let { workerHandler.removeCallbacks(it) }
        autoCancelRunnable?.let { workerHandler.removeCallbacks(it) }
        workerHandler.post {
            // 若正处于断网窗口内，在断网状态下 cancel 再恢复网络，防止 XMSF 重连后把旧岛同步回来
            val inWindow = restoreNetworkRunnable != null
            if (inWindow) {
                restoreNetworkRunnable?.let { workerHandler.removeCallbacks(it) }
            }
            val needRestore = inWindow || (ShizukuIslandHelper.isReady() && isShizukuBypassEnabled(appCtx))
            var bypassed = false
            if (needRestore) {
                bypassed = ShizukuIslandHelper.setXmsfNetworkingEnabled(appCtx, false)
                if (bypassed) Thread.sleep(30)
            }
            try {
                val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.cancel(NOTIF_ID)
            } catch (_: Throwable) {}
            if (needRestore) {
                val r = Runnable {
                    try { ShizukuIslandHelper.setXmsfNetworkingEnabled(appCtx, true) } catch (_: Throwable) {}
                }
                restoreNetworkRunnable = r
                workerHandler.postDelayed(r, if (bypassed) 800L else 150L)
            }
            nativeShowing = false
        }
    }

    // ---------- 预览与测试 ----------

    /**
     * 设置页预览。
     * mode: auto（展开大岛计时） | compact（挖孔小胶囊） | result（完成结果岛） | nativeTest（强制原生直连测试）
     * 主线程调用时异步投递；子线程调用时同步等待结果（最多 3.5s）返回真实投递结果。
     */
    fun previewNative(ctx: Context, mode: String): Map<String, Any> {
        val appCtx = ctx.applicationContext
        val isTest = mode == "nativeTest"
        val canTryNative = if (isTest) {
            isXiaomiFamily() && notificationsGranted(appCtx)
        } else {
            shouldRouteNative(appCtx)
        }
        if (!canTryNative) {
            return statusMap(appCtx).toMutableMap().apply {
                put("fallbackFloating", true)
                put("sentOk", false)
            }
        }

        val phase = when (mode) {
            "result" -> "done"
            else -> "running"
        }
        val req = when (mode) {
            "compact" -> UpdateRequest("running", false, "正在执行任务", "已进入目标页面，正在执行操作…", null, false, compactOnly = true)
            "result" -> UpdateRequest("done", false, "随身智能体 · 任务已完成", "练习已完成，共答对 9/10 题，结果已整理完毕。", "练习已完成，共答对 9/10 题，结果已整理完毕。", true, compactOnly = false)
            else -> UpdateRequest(phase, false, "正在执行手机任务", "随身智能体正在识别屏幕并执行操作…", null, mode != "compact", compactOnly = false)
        }

        if (taskStartEpochMs == 0L) taskStartEpochMs = System.currentTimeMillis()

        if (Looper.myLooper() == Looper.getMainLooper()) {
            scheduleUpdate(appCtx, req, immediate = true, cancelBeforePost = true, autoDismissMs = if (phase == "done") 20_000L else 25_000L)
            mainHandler.postDelayed({ OverlayController.hideFloatingForNative(appCtx) }, 250L)
            return statusMap(appCtx).toMutableMap().apply {
                put("fallbackFloating", false)
                put("sentAsync", true)
            }
        }

        val latch = CountDownLatch(1)
        val okRef = AtomicReference(false)
        val msgRef = AtomicReference<String?>(null)
        val useBypass = ShizukuIslandHelper.isReady() && isShizukuBypassEnabled(appCtx)
        debounceRunnable?.let { workerHandler.removeCallbacks(it) }
        autoCancelRunnable?.let { workerHandler.removeCallbacks(it) }
        workerHandler.post {
            val ok = doNotifyOnWorker(appCtx, req, cancelBeforePost = true, onDone = { success, msg ->
                okRef.set(success)
                msgRef.set(msg)
            }, allowFallback = false)
            latch.countDown()
        }
        val finished = try {
            latch.await(3_500L, TimeUnit.MILLISECONDS)
        } catch (_: Throwable) {
            false
        }
        val ok = finished && okRef.get()
        val msg = msgRef.get()
        if (ok) {
            lastBypassUsed = useBypass
            OverlayController.hideFloatingForNative(appCtx)
            scheduleAutoDismiss(appCtx, if (phase == "done") 20_000L else 25_000L)
        }
        return statusMap(appCtx).toMutableMap().apply {
            put("fallbackFloating", !ok)
            put("sentOk", ok)
            put("shizukuBypassed", useBypass)
            if (msg != null) put("sendMessage", msg)
        }
    }

    private fun scheduleUpdate(
        appCtx: Context,
        req: UpdateRequest,
        immediate: Boolean,
        cancelBeforePost: Boolean = false,
        autoDismissMs: Long? = null
    ) {
        debounceRunnable?.let { workerHandler.removeCallbacks(it) }
        val r = Runnable {
            doNotifyOnWorker(appCtx, req, cancelBeforePost, allowFallback = true)
            if (autoDismissMs != null) scheduleAutoDismiss(appCtx, autoDismissMs)
        }
        debounceRunnable = r
        if (immediate) workerHandler.post(r) else workerHandler.postDelayed(r, 300L)
    }

    private fun scheduleAutoDismiss(appCtx: Context, delayMs: Long) {
        autoCancelRunnable?.let { workerHandler.removeCallbacks(it) }
        val r = Runnable {
            cancelNativeAsync(appCtx)
            taskStartEpochMs = 0L
        }
        autoCancelRunnable = r
        workerHandler.postDelayed(r, delayMs)
    }

    /**
     * worker 线程同步执行原生岛投递（含 Shizuku XMSF 短暂断网绕过）。
     * 返回是否可视为投递成功。
     */
    private fun doNotifyOnWorker(
        appCtx: Context,
        req: UpdateRequest,
        cancelBeforePost: Boolean,
        onDone: (Boolean, String?) -> Unit = { _, _ -> },
        allowFallback: Boolean
    ): Boolean {
        if (!notificationsGranted(appCtx)) {
            onDone(false, "通知权限未开启")
            return false
        }
        try {
            ensureChannel(appCtx)
        } catch (t: Throwable) {
            lastPostError = t.message
            onDone(false, t.message)
            return false
        }

        if (taskStartEpochMs == 0L) taskStartEpochMs = System.currentTimeMillis()

        val useBypass = isShizukuBypassEnabled(appCtx) && ShizukuIslandHelper.isReady()
        val isCn = ShizukuIslandHelper.isCnRom()
        lastBypassUsed = useBypass

        var bypassed = false
        if (useBypass) {
            bypassed = ShizukuIslandHelper.setXmsfNetworkingEnabled(appCtx, false)
            Thread.sleep(if (bypassed) 50L else 15L)
        }

        // 阶段或形态变化时才先 cancel 再发（触发系统重新展开/刷新大岛），普通文字刷新直接原地更新不闪烁
        val structuralChange = req.phase != lastPhase ||
            (req.expand ?: false) != lastExpandSent || cancelBeforePost
        val doCancelFirst = cancelBeforePost || (structuralChange && nativeShowing)

        var success = false
        var msg: String? = null
        try {
            val notif = buildNativeNotification(appCtx, req)
            val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (doCancelFirst) {
                nm.cancel(NOTIF_ID)
                Thread.sleep(25L)
            }
            nm.notify(NOTIF_ID, notif)
            nativeShowing = true
            lastPhase = req.phase
            lastExpandSent = req.expand ?: false
            success = true

            if (useBypass && !bypassed && isCn) {
                // 国行防火墙规则下发失败：XMSF 未绕过，原生大概率被系统拦截，切回悬浮兜底避免两头空
                success = false
                msg = "国行绕过防火墙规则下发失败（Shizuku 防火墙接口未生效），已切回悬浮岛"
                try { nm.cancel(NOTIF_ID) } catch (_: Throwable) {}
                nativeShowing = false
            }
        } catch (t: Throwable) {
            lastPostError = t.message ?: t.toString()
            nativeShowing = false
            success = false
            msg = lastPostError
            Log.w(TAG, "native notify failed", t)
        } finally {
            if (useBypass) {
                restoreNetworkRunnable?.let { workerHandler.removeCallbacks(it) }
                val r = Runnable {
                    try { ShizukuIslandHelper.setXmsfNetworkingEnabled(appCtx, true) } catch (_: Throwable) {}
                    restoreNetworkRunnable = null
                }
                restoreNetworkRunnable = r
                workerHandler.postDelayed(r, if (bypassed) 1000L else 150L)
            }
        }

        if (!success && allowFallback) {
            OverlayController.showFloatingFallback(
                appCtx,
                req.text,
                req.paused,
                req.detail,
                req.phase,
                req.resultText,
                req.expand
            )
        }
        onDone(success, msg)
        return success
    }

    // ---------- 通知构建（HyperIsland ToolKit 标准模板） ----------

    private fun ensureChannel(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val ch = nm.getNotificationChannel(ISLAND_CHANNEL_ID)
        if (ch == null) {
            val c = NotificationChannel(ISLAND_CHANNEL_ID, "灵动岛原生状态", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "小米澎湃 OS 原生超级岛任务进度状态"
                setShowBadge(false)
                enableVibration(false)
                vibrationPattern = longArrayOf(0)
            }
            nm.createNotificationChannel(c)
        }
    }

    private fun loadAppIconBitmap(ctx: Context): Bitmap {
        val size = (96 * ctx.resources.displayMetrics.density).toInt().coerceIn(72, 240)
        val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        try {
            val d = ctx.packageManager.getApplicationIcon(ctx.packageName)
            d.setBounds(0, 0, size, size)
            d.draw(canvas)
        } catch (_: Throwable) {
            canvas.drawColor(0xFF6C5CE7.toInt())
        }
        return out
    }

    private fun cleanText(s: String?, maxLen: Int): String {
        val t = s.orEmpty().replace('\u0000', ' ').replace(Regex("\\s+"), " ").trim()
        return if (t.length > maxLen) t.substring(0, maxLen) + "…" else t
    }

    private fun buildNativeNotification(ctx: Context, req: UpdateRequest): android.app.Notification {
        val phase = req.phase
        val isDone = phase == "done" || phase == "result" || phase == "error" || phase == "failed"
        val rawHead = cleanText(req.text, 30).ifBlank { "随身智能体任务运行中" }
        val title = when {
            req.paused -> "随身智能体 · 已暂停"
            isDone -> if (phase == "done" || phase == "result") "随身智能体 · 已完成" else "随身智能体 · 已停止"
            else -> rawHead.take(20)
        }
        val body = cleanText(req.resultText ?: req.detail ?: req.text, 60).ifBlank { "正在执行任务…" }
        val shortTicker = if (req.paused) "已暂停" else if (isDone) "已完成" else cleanText(req.text, 12).ifBlank { "执行中" }

        val expandNow = !req.compactOnly && (req.expand ?: false)
        val kit = HyperIslandNotification.Builder(ctx, "pocket_agent_task", shortTicker)
        kit.setEnableFloat(expandNow && !isDone)
        kit.setShowNotification(false)
        kit.setReopen(true)
        kit.setShowSmallIcon(true)
        kit.setIslandFirstFloat(false)
        kit.setIslandConfig(
            2,
            if (isDone) 20_000 else 86_400_000,
            false,
            false,
            ACCENT,
            if (expandNow) 3500 else 0,
            true
        )
        kit.setSmallIsland(PIC_KEY)
        if (isDone || req.paused) {
            val left = ImageTextInfoLeft(
                1,
                null,
                TextInfo(
                    if (req.paused) "已暂停任务" else title,
                    body.take(32),
                    false,
                    null
                ),
                null
            )
            kit.setBigIslandInfo(left, null, null, null, null)
        } else {
            kit.setBigIslandCountUp(taskStartEpochMs, PIC_KEY)
        }

        val root = JSONObject(kit.buildJsonParam())
        val pv2 = root.optJSONObject("param_v2") ?: JSONObject().also { root.put("param_v2", it) }
        pv2.put("protocol", 1)
        pv2.put("business", "pocket_agent_task")
        pv2.put("ticker", shortTicker)
        pv2.put("updatable", true)
        pv2.put("isShowNotification", false)
        pv2.put("reopen", true)

        val pi = pv2.optJSONObject("param_island")
        if (pi != null) {
            pi.put("islandProperty", 1)
            val big = pi.optJSONObject("bigIslandArea")
            val digit = big?.optJSONObject("sameWidthDigitInfo")
            if (digit != null && !isDone && !req.paused) {
                digit.put("content", shortTicker)
                digit.put("showHighlightColor", true)
                val timerObj = JSONObject()
                timerObj.put("timerType", 1)
                timerObj.put("timerWhen", taskStartEpochMs)
                timerObj.put("timerSystemCurrent", System.currentTimeMillis())
                digit.put("timerInfo", timerObj)
            }
        }

        val baseInfo = JSONObject()
        baseInfo.put("type", 1)
        baseInfo.put("title", title)
        baseInfo.put("content", body)
        pv2.put("baseInfo", baseInfo)

        val paramJson = root.toString()

        val launchIntent = Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val piIntent = PendingIntent.getActivity(
            ctx, NOTIF_ID, launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val smallIconRes = if (ctx.applicationInfo.icon != 0) ctx.applicationInfo.icon else android.R.drawable.ic_dialog_info
        val iconBitmap = loadAppIconBitmap(ctx)

        val dismissIntent = Intent(ctx, ControlActionReceiver::class.java).apply {
            action = ACTION_DISMISS_ISLAND
        }
        val dismissPi = PendingIntent.getBroadcast(
            ctx, NOTIF_ID + 1, dismissIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(ctx, ISLAND_CHANNEL_ID)
            .setSmallIcon(smallIconRes)
            .setContentTitle(title)
            .setContentText(body)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setOngoing(!isDone)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setContentIntent(piIntent)
            .addAction(0, "收起", dismissPi)
            .addExtras(kit.buildResourceBundle())

        val notif = builder.build()
        val pics = Bundle()
        pics.putParcelable(PICS_BUNDLE_KEY, Icon.createWithBitmap(iconBitmap))
        notif.extras.putBundle("miui.focus.pics", pics)
        notif.extras.putString("miui.focus.param", paramJson)
        notif.extras.putString("miui.focus.ticker", shortTicker)
        return notif
    }

    // ---------- 系统设置跳转 ----------

    fun openAppNotificationSettings(ctx: Context): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, ctx.packageName)
                if (ctx !is android.app.Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            ctx.startActivity(intent)
            true
        } catch (_: Throwable) {
            try {
                val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:${ctx.packageName}")
                    if (ctx !is android.app.Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                ctx.startActivity(intent)
                true
            } catch (_: Throwable) {
                false
            }
        }
    }
}
