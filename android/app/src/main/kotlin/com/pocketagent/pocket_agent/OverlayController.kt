package com.pocketagent.pocket_agent

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.text.TextUtils
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.view.animation.PathInterpolator
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * 灵动岛（对标小米澎湃OS「超级岛」显示效果）：
 * - 小岛（摘要态）：嵌在顶部挖孔/状态栏高度的纯黑 #000000 全圆角胶囊（无任何描边），
 *   左侧状态小圆图标 + 极简计时（mm:ss 等宽不跳动）或「已完成 / 已暂停」，小巧克制不挡状态栏时间与电量。
 * - 大岛（展开态）：以小岛顶部中心（挖孔位置）为锚点，平滑弹性撑开成纯黑大圆角卡，
 *   顶部状态胶囊行 + 状态色小标签 + 白色粗体主步骤 + 精简正文 + 深灰胶囊操作按钮 + 底部标志性小横条。
 * - 交互：点小岛展开；长按关闭；大岛下滑打开对话；任务完成原地平滑形变为结果岛（复制结果 / 打开对话）；
 *   非用户手动停止时自动收回小岛，再驻留片刻自动消退。
 */
object OverlayController {
    private val mainHandler = Handler(Looper.getMainLooper())

    // 外层窗口根（透明）与内部纯黑胶囊容器
    private var windowRoot: FrameLayout? = null
    private var islandBox: FrameLayout? = null
    private var islandBg: GradientDrawable? = null
    private var compactView: View? = null
    private var expandedView: View? = null
    private var lp: WindowManager.LayoutParams? = null
    private var sizeAnimator: ValueAnimator? = null

    // 当前状态（均在主线程读写）
    private var stepText: String = "任务运行中"
    private var detailText: String = ""
    private var resultText: String = ""
    private var phase: String = "running" // running | done | stopped | error
    private var paused: Boolean = false
    private var expanded: Boolean = false
    private var userCollapsed: Boolean = false
    private var previewHold: Boolean = false // 预览模式延长驻留，方便查看
    private var actionSignature: String = ""
    private var forcePlainOverlay: Boolean = false

    // 计时状态
    private var accumulatedMs: Long = 0L
    private var lastResumeUptime: Long = 0L
    private var timerRunning: Boolean = false

    // 代际标记，避免旧的延迟任务干扰新状态
    private var generation: Int = 0

    private var tickRunnable: Runnable? = null
    private var autoCollapseRunnable: Runnable? = null
    private var autoDismissRunnable: Runnable? = null
    private var longPressRunnable: Runnable? = null

    // 小米超级岛视觉常量
    private val BLACK_ISLAND = Color.parseColor("#FF000000")
    private val WHITE_TEXT = Color.parseColor("#FFFFFFFF")
    private val SUBTLE_TEXT = Color.parseColor("#C7FFFFFF")
    private val MUTED_TEXT = Color.parseColor("#8CFFFFFF")
    private val BTN_BG = Color.parseColor("#FF262626")
    private val BTN_TEXT = Color.parseColor("#FFF2F2F2")

    fun canDraw(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= 23) Settings.canDrawOverlays(context) else true
    }

    // ---------- 兼容旧接口 ----------

    fun show(context: Context, text: String, paused: Boolean): Boolean {
        return showInternal(context, text, paused, null, "running", null, null)
    }

    fun update(text: String, paused: Boolean) {
        // 任务仍在运行时（currentToken 非空），允许进度更新把被隐藏/自动消退的岛重新拉起；
        // 任务结束后 currentToken 为空，更新只刷新已存在的视图，绝不复活已关闭的岛。
        val canCreate = TaskRuntime.currentToken.isNotEmpty()
        showInternal(null, text, paused, null, null, null, null, allowShow = canCreate)
    }

    fun hide(context: Context) {
        mainHandler.post { hideOnMain(context.applicationContext) }
    }

    // ---------- 对外接口（签名保持与 MainActivity / Service 一致） ----------

    fun showInternal(
        context: Context?,
        text: String,
        paused: Boolean,
        detail: String?,
        newPhase: String?,
        newResultText: String?,
        expand: Boolean?,
        allowShow: Boolean = true
    ): Boolean {
        TaskRuntime.lastStepText = text
        TaskRuntime.isPaused = paused
        val work = Runnable {
            val appCtx = context?.applicationContext ?: OverlayContextHolder.appCtx ?: return@Runnable
            if (OverlayContextHolder.appCtx == null) OverlayContextHolder.appCtx = appCtx
            if (HyperIsland.routeUpdate(appCtx, text, paused, detail, newPhase, newResultText, expand, allowShow)) {
                hideFloatingOnly(appCtx)
                return@Runnable
            }
            if (!allowShow && (windowRoot == null || windowRoot?.parent == null)) return@Runnable
            applyUpdateOnMain(appCtx, text, paused, detail, newPhase, newResultText, expand, allowShow)
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            work.run()
            return windowRoot != null
        }
        mainHandler.post(work)
        return true
    }

    fun showResult(context: Context, text: String, phaseArg: String, title: String? = null) {
        OverlayContextHolder.appCtx = context.applicationContext
        mainHandler.post {
            val appCtx = context.applicationContext
            if (HyperIsland.routeResult(appCtx, text, phaseArg, title)) {
                hideFloatingOnly(appCtx)
                return@post
            }
            if (!canDraw(appCtx)) return@post
            val head = title?.takeIf { it.isNotBlank() }
            val body = text.trim()
            val summary = if (body.isNotEmpty()) body else head ?: "任务已完成"
            val wasShowing = windowRoot != null && windowRoot?.parent != null

            generation++
            clearCallbacks()
            previewHold = false
            stepText = summary
            resultText = body
            detailText = ""
            phase = phaseArg
            paused = false
            userCollapsed = false
            accumulatedMs = 0L
            timerRunning = false
            expanded = true

            renderState(appCtx, animateShape = wasShowing, animateAppear = !wasShowing)
            scheduleAutoCollapse(if (previewHold) 20000 else 9000)
        }
    }

    fun showPreview(context: Context, mode: String = "auto") {
        OverlayContextHolder.appCtx = context.applicationContext
        mainHandler.post {
            val appCtx = context.applicationContext
            if (HyperIsland.shouldRouteNative(appCtx)) {
                HyperIsland.previewNative(appCtx, if (mode == "native") "auto" else mode)
                hideFloatingOnly(appCtx)
                return@post
            }
            if (!canDraw(appCtx)) return@post
            val wasShowing = windowRoot != null && windowRoot?.parent != null
            when (mode) {
                "compact" -> {
                    generation++
                    clearCallbacks()
                    previewHold = true
                    phase = "running"
                    stepText = "正在执行：自动完成练习"
                    detailText = "已进入练习页面，正在识别题目选项…"
                    resultText = ""
                    paused = false
                    accumulatedMs = 0L
                    lastResumeUptime = SystemClock.uptimeMillis()
                    timerRunning = true
                    userCollapsed = true
                    expanded = false
                    renderState(appCtx, animateShape = wasShowing, animateAppear = !wasShowing)
                    startTicker()
                    schedulePreviewAutoHide(16000)
                }
                "result" -> {
                    showResult(
                        appCtx,
                        "已完成本次练习：共 10 题，答对 9 题。错题解析已整理，点下方「复制结果」可直接复制这段内容。",
                        "done"
                    )
                    previewHold = true
                    scheduleAutoCollapse(18000)
                }
                else -> {
                    generation++
                    clearCallbacks()
                    previewHold = true
                    phase = "running"
                    stepText = "正在执行：自动完成练习"
                    detailText = "正在读取课程页面与题目内容，自动规划答题步骤…"
                    resultText = ""
                    paused = false
                    accumulatedMs = 0L
                    lastResumeUptime = SystemClock.uptimeMillis()
                    timerRunning = true
                    userCollapsed = false
                    expanded = true
                    renderState(appCtx, animateShape = wasShowing, animateAppear = !wasShowing)
                    startTicker()
                    scheduleAutoCollapse(7000)
                }
            }
        }
    }

    // ---------- 内部实现 ----------

    private object OverlayContextHolder {
        @Volatile
        var appCtx: Context? = null
    }

    private fun applyUpdateOnMain(
        appCtx: Context,
        text: String,
        pausedNew: Boolean,
        detail: String?,
        newPhase: String?,
        newResultText: String?,
        expand: Boolean?,
        allowShow: Boolean
    ): Boolean {
        if (!canDraw(appCtx)) return false
        OverlayContextHolder.appCtx = appCtx
        val wasShowing = windowRoot != null && windowRoot?.parent != null
        val oldPhase = phase
        val oldExpanded = expanded

        val np = newPhase ?: (if (wasShowing) phase else "running")
        val isFreshTask = !wasShowing || (oldPhase != "running" && np == "running")

        if (isFreshTask) {
            forcePlainOverlay = false
            generation++
            clearCallbacks()
            previewHold = false
            accumulatedMs = 0L
            lastResumeUptime = SystemClock.uptimeMillis()
            timerRunning = true
            userCollapsed = false
            resultText = ""
            detailText = ""
            expanded = expand ?: true
        }

        stepText = text
        val nowUp = SystemClock.uptimeMillis()
        if (paused != pausedNew && np == "running") {
            if (pausedNew) {
                accumulatedMs += (nowUp - lastResumeUptime).coerceAtLeast(0)
            } else {
                lastResumeUptime = nowUp
            }
        }
        paused = pausedNew
        if (detail != null) detailText = detail
        if (newPhase != null) {
            phase = newPhase
            if (np != "running" && timerRunning) {
                timerRunning = false
                accumulatedMs += (SystemClock.uptimeMillis() - lastResumeUptime).coerceAtLeast(0)
            }
        }
        if (newResultText != null) resultText = newResultText

        if (expand != null) {
            expanded = expand
            userCollapsed = !expand
        } else if (np != "running" && oldPhase == "running" && !userCollapsed) {
            expanded = true
        }

        if (!wasShowing && !allowShow) return false

        if (!wasShowing) {
            renderState(appCtx, animateShape = false, animateAppear = true)
            startTicker()
            if (expanded) scheduleAutoCollapse(4500)
        } else if (expanded != oldExpanded) {
            renderState(appCtx, animateShape = true, animateAppear = false)
            if (expanded && !userCollapsed) scheduleAutoCollapse(if (np == "running") 5000 else 10000)
        } else {
            // 展开/收起状态未变：原地刷新文字，不重建 View，避免闪烁或打断按钮点击
            refreshTexts(appCtx)
            if (np == "running") {
                startTicker()
                if (expanded && !userCollapsed && expand == null) scheduleAutoCollapse(5000)
            }
        }

        if (isFreshTask) {
            if (expanded) scheduleAutoCollapse(4500)
        } else if (np != oldPhase) {
            if (expanded) scheduleAutoCollapse(if (previewHold) 16000 else 9000)
            else scheduleAutoDismiss(20000)
        }
        return true
    }

    private fun clearCallbacks() {
        tickRunnable?.let { mainHandler.removeCallbacks(it) }
        autoCollapseRunnable?.let { mainHandler.removeCallbacks(it) }
        autoDismissRunnable?.let { mainHandler.removeCallbacks(it) }
        longPressRunnable?.let { mainHandler.removeCallbacks(it) }
        tickRunnable = null
        autoCollapseRunnable = null
        autoDismissRunnable = null
        longPressRunnable = null
    }

    private fun currentElapsedMs(): Long {
        val base = accumulatedMs
        if (timerRunning && phase == "running" && !paused) {
            return (base + (SystemClock.uptimeMillis() - lastResumeUptime)).coerceAtLeast(0)
        }
        return base.coerceAtLeast(0)
    }

    private fun formatClock(ms: Long): String {
        val totalSec = (ms / 1000L).coerceAtLeast(0)
        val h = totalSec / 3600L
        val m = (totalSec % 3600L) / 60L
        val s = totalSec % 60L
        return if (h > 0) String.format("%d:%02d:%02d", h, m, s)
        else String.format("%02d:%02d", m, s)
    }

    private fun startTicker() {
        tickRunnable?.let { mainHandler.removeCallbacks(it) }
        val gen = generation
        val r = object : Runnable {
            override fun run() {
                if (gen != generation) return
                val root = windowRoot
                if (root == null || root.parent == null) return
                if (phase == "running" && !paused) {
                    val clock = formatClock(currentElapsedMs())
                    root.findViewWithTag<TextView>("island_compact_timer")?.text = clock
                    root.findViewWithTag<TextView>("island_timer")?.text = clock
                }
                mainHandler.postDelayed(this, 500)
            }
        }
        tickRunnable = r
        mainHandler.post(r)
    }

    private fun scheduleAutoCollapse(delayMs: Long) {
        autoCollapseRunnable?.let { mainHandler.removeCallbacks(it) }
        val gen = generation
        val r = Runnable {
            if (gen != generation) return@Runnable
            val appCtx = OverlayContextHolder.appCtx ?: return@Runnable
            expanded = false
            userCollapsed = true
            renderState(appCtx, animateShape = true, animateAppear = false)
            if (phase != "running" && !previewHold) scheduleAutoDismiss(18000)
            else if (phase != "running" && previewHold) scheduleAutoDismiss(45000)
        }
        autoCollapseRunnable = r
        mainHandler.postDelayed(r, delayMs)
    }

    private fun scheduleAutoDismiss(delayMs: Long) {
        autoDismissRunnable?.let { mainHandler.removeCallbacks(it) }
        val gen = generation
        val r = Runnable {
            if (gen != generation) return@Runnable
            if (phase != "running") {
                val appCtx = OverlayContextHolder.appCtx ?: return@Runnable
                hideOnMain(appCtx)
            }
        }
        autoDismissRunnable = r
        mainHandler.postDelayed(r, delayMs)
    }

    private fun dp(ctx: Context, v: Float): Int =
        (v * ctx.resources.displayMetrics.density).roundToInt()

    private fun roundBg(color: Int, radiusDp: Float, ctx: Context): GradientDrawable {
        return GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(ctx, radiusDp).toFloat()
            setColor(color)
        }
    }

    private fun pillBg(color: Int, ctx: Context): GradientDrawable {
        return GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(color)
        }
    }

    private fun accentColor(): Int = when (phase) {
        "done" -> Color.parseColor("#FF34D399")
        "stopped" -> Color.parseColor("#FFFBBF24")
        "error" -> Color.parseColor("#FFF87171")
        else -> if (paused) Color.parseColor("#FFFBBF24") else Color.parseColor("#FF7C6CF6")
    }

    private fun badgeLabel(): String = when (phase) {
        "done" -> "已完成"
        "stopped" -> "已停止"
        "error" -> "执行异常"
        else -> if (paused) "已暂停" else "执行中"
    }

    private fun badgeColor(): Int = when (phase) {
        "done" -> Color.parseColor("#FF34D399")
        "stopped" -> Color.parseColor("#FFFBBF24")
        "error" -> Color.parseColor("#FFFB7185")
        else -> if (paused) Color.parseColor("#FFFBBF24") else Color.parseColor("#FF4ADE80")
    }

    private fun shortStep(s: String, max: Int = 24): String {
        val t = s.replace(Regex("\\s+"), " ").trim()
        return if (t.length > max) t.substring(0, max) + "…" else t
    }

    private fun makeMiniIcon(ctx: Context, sizeDp: Float): TextView {
        val tv = TextView(ctx)
        tv.gravity = Gravity.CENTER
        tv.textSize = 10f
        tv.setTextColor(Color.WHITE)
        tv.typeface = Typeface.DEFAULT_BOLD
        tv.text = when (phase) {
            "done" -> "✓"
            "error" -> "!"
            "stopped" -> "■"
            else -> if (paused) "❚" else "✦"
        }
        tv.background = pillBg(accentColor(), ctx)
        tv.layoutParams = LinearLayout.LayoutParams(dp(ctx, sizeDp), dp(ctx, sizeDp))
        return tv
    }

    private fun hideFloatingOnly(appCtx: Context) {
        hideOnMain(appCtx, alsoCancelNative = false)
    }

    /** 原生超级岛已成功投递时收起屏幕悬浮岛（不取消原生通知，避免双岛重叠） */
    fun hideFloatingForNative(context: Context) {
        mainHandler.post {
            hideFloatingOnly(context.applicationContext)
        }
    }

    /** 原生通道异步投递失败（如国行防火墙接口被拒）时，直接把挖孔悬浮岛补显示出来，保证绝不两头空 */
    fun showFloatingFallback(
        context: Context,
        text: String,
        paused: Boolean,
        detail: String?,
        phase: String?,
        resultText: String?,
        expand: Boolean?
    ) {
        mainHandler.post {
            val appCtx = context.applicationContext
            OverlayContextHolder.appCtx = appCtx
            if (!canDraw(appCtx)) return@post
            applyUpdateOnMain(appCtx, text, paused, detail, phase, resultText, expand, true)
        }
    }

    private fun schedulePreviewAutoHide(delayMs: Long) {
        autoDismissRunnable?.let { mainHandler.removeCallbacks(it) }
        val gen = generation
        val r = Runnable {
            if (gen != generation) return@Runnable
            val appCtx = OverlayContextHolder.appCtx ?: return@Runnable
            hideOnMain(appCtx)
        }
        autoDismissRunnable = r
        mainHandler.postDelayed(r, delayMs)
    }

    private fun hideOnMain(appCtx: Context, alsoCancelNative: Boolean = true) {
        if (alsoCancelNative) {
            HyperIsland.cancel(appCtx)
        }
        generation++
        clearCallbacks()
        sizeAnimator?.cancel()
        sizeAnimator = null
        timerRunning = false
        try {
            val v = windowRoot
            if (v != null && v.parent != null) {
                val wm = appCtx.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                wm.removeView(v)
            }
        } catch (_: Exception) {
        }
        windowRoot = null
        forcePlainOverlay = false
        islandBox = null
        islandBg = null
        compactView = null
        expandedView = null
        lp = null
    }

    private fun safeAddOrUpdate(
        ctx: Context,
        wm: WindowManager,
        root: View,
        params: WindowManager.LayoutParams
    ): Boolean {
        try {
            if (root.parent == null) wm.addView(root, params) else wm.updateViewLayout(root, params)
            return true
        } catch (e: Exception) {
            android.util.Log.w("OverlayController", "attach island failed type=${params.type}: ${e.message}")
            // 失败时 ViewRootImpl 可能残留非空 parent，必须清理并重建全新 View，绝不能原地 update
            try { wm.removeViewImmediate(root) } catch (_: Exception) {}
            if (windowRoot === root) {
                windowRoot = null
                islandBox = null
                islandBg = null
                compactView = null
                expandedView = null
                lp = null
            }
            if (params.type != WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY) {
                forcePlainOverlay = true
                mainHandler.post {
                    renderState(ctx.applicationContext, animateShape = false, animateAppear = false)
                }
            }
            return false
        }
    }

    private fun windowParams(ctx: Context, useAccessibilityType: Boolean): WindowManager.LayoutParams {
        // 关键：系统设置、学习通、考试/安全页面常带 HIDE_NON_SYSTEM_OVERLAY_WINDOWS 标志，
        // 会强制隐藏 TYPE_APPLICATION_OVERLAY（mForceHideNonSystemOverlayWindow=true）。
        // 使用无障碍服务挂载的 TYPE_ACCESSIBILITY_OVERLAY（与手表鼠标光标同一通道），
        // 既不受该隐藏标志影响，也不需要悬浮窗权限，且按钮仍可正常点击。
        val type = if (useAccessibilityType) {
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
        } else {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        }
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                    WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            android.graphics.PixelFormat.TRANSLUCENT
        )
        if (useAccessibilityType) {
            // 对齐无障碍悬浮窗的标准精简参数（与手表鼠标光标一致），确保 token 正常且不被拒
        } else if (Build.VERSION.SDK_INT >= 28) {
            try {
                params.layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            } catch (_: Exception) {}
        }
        if (!useAccessibilityType && Build.VERSION.SDK_INT >= 30) {
            try { params.fitInsetsTypes = 0 } catch (_: Exception) {}
        }
        params.gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
        params.x = 0
        val isLand = ctx.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        // 小岛/大岛共享同一个顶部锚点（状态栏挖孔高度内），切换时从该点向四周形变
        params.y = if (isLand) dp(ctx, 8f) else dp(ctx, 4f)
        return params
    }

    // ---------- 状态渲染与平滑形变 ----------

    private fun expandedWidthPx(ctx: Context): Int {
        val screenW = ctx.resources.displayMetrics.widthPixels
        val isLand = ctx.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        return if (isLand) minOf(dp(ctx, 380f), (screenW * 0.52f).toInt())
        else minOf(dp(ctx, 340f), (screenW * 0.88f).toInt())
    }

    private fun anchorYPx(ctx: Context, isExpanded: Boolean): Int {
        val isLand = ctx.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        return if (isExpanded) (if (isLand) dp(ctx, 26f) else dp(ctx, 38f))
        else (if (isLand) dp(ctx, 8f) else dp(ctx, 4f))
    }

    private fun compactHeightPx(ctx: Context): Int = dp(ctx, 32f)
    private fun radiusFor(isExpanded: Boolean, ctx: Context): Float =
        dp(ctx, if (isExpanded) 32f else 16f).toFloat()

    private fun renderState(ctx: Context, animateShape: Boolean, animateAppear: Boolean) {
        val svc = if (!forcePlainOverlay) PocketAccessibilityService.instance else null
        if (!canDraw(ctx) && svc == null) return
        val appWm = if (svc != null) {
            svc.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        } else {
            ctx.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        }
        var root = windowRoot
        var params = lp
        val isNew = root == null || params == null || root.parent == null
        if (isNew) {
            // 优先用无障碍服务上下文挂载 TYPE_ACCESSIBILITY_OVERLAY（穿透防悬浮窗遮挡页）
            val hostCtx: Context = svc ?: ctx
            root = FrameLayout(hostCtx)
            params = windowParams(ctx, svc != null)
            lp = params
            val box = FrameLayout(ctx)
            val bg = roundBg(BLACK_ISLAND, if (expanded) 30f else 16f, ctx)
            box.background = bg
            box.elevation = dp(ctx, 10f).toFloat()
            islandBox = box
            islandBg = bg
            root.addView(box, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            ))
            windowRoot = root
        }

        val box = islandBox!!
        box.removeAllViews()
        actionSignature = ""

        // 构建两份视图并常驻于容器内，通过透明度/缩放切换，背景容器尺寸平滑过渡
        val cView = buildCompact(ctx)
        val eView = buildExpanded(ctx)
        compactView = cView
        expandedView = eView
        box.addView(cView, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.WRAP_CONTENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
            Gravity.CENTER
        ))
        box.addView(eView, FrameLayout.LayoutParams(
            expandedWidthPx(ctx),
            FrameLayout.LayoutParams.WRAP_CONTENT
        ))
        refreshTexts(ctx)

        // 测量两份内容的真实尺寸以驱动平滑宽高动画
        val cw = measureWidth(cView, 0)
        val ch = compactHeightPx(ctx)
        val ew = expandedWidthPx(ctx)
        val eh = measureHeight(eView, ew)

        cView.visibility = if (expanded) View.GONE else View.VISIBLE
        eView.visibility = if (expanded) View.VISIBLE else View.GONE
        cView.alpha = if (expanded) 0f else 1f
        eView.alpha = if (expanded) 1f else 0f

        val targetW = if (expanded) ew else cw
        val targetH = if (expanded) eh else ch

        params.width = targetW
        params.height = targetH
        params.y = anchorYPx(ctx, expanded)

        if (isNew || !animateShape) {
            sizeAnimator?.cancel()
            sizeAnimator = null
            islandBg?.cornerRadius = radiusFor(expanded, ctx)
            val okAttach = safeAddOrUpdate(ctx, appWm, root, params)
            if (!okAttach) return
            if (animateAppear) {
                root.alpha = 0f
                root.scaleX = 0.92f
                root.scaleY = 0.92f
                root.pivotX = targetW / 2f
                root.pivotY = 0f
                root.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(240).start()
            }
        } else {
            if (!safeAddOrUpdate(ctx, appWm, root, params)) return
            animateShapeTo(ctx, targetW, targetH)
        }
    }

    private fun measureWidth(v: View, fixedWidth: Int): Int {
        val wSpec = if (fixedWidth > 0) View.MeasureSpec.makeMeasureSpec(fixedWidth, View.MeasureSpec.EXACTLY)
        else View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        val hSpec = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        v.measure(wSpec, hSpec)
        return v.measuredWidth
    }

    private fun measureHeight(v: View, width: Int): Int {
        val wSpec = View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY)
        val hSpec = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        v.measure(wSpec, hSpec)
        return v.measuredHeight
    }

    private fun animateShapeTo(ctx: Context, targetW: Int, targetH: Int) {
        val params = lp ?: return
        val root = windowRoot ?: return
        val wm = ctx.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        sizeAnimator?.cancel()

        val startW = if (root.width > 0) root.width else params.width
        val startH = if (root.height > 0) root.height else params.height
        val startY = params.y
        val endY = anchorYPx(ctx, expanded)
        val startR = islandBg?.cornerRadius ?: 0f
        val endR = radiusFor(expanded, ctx)

        // 切换新旧子视图的可见性并做内容交叉淡入淡出 + 弹性缩放
        val inView = if (expanded) expandedView else compactView
        val outView = if (expanded) compactView else expandedView
        outView?.animate()?.cancel()
        outView?.animate()?.alpha(0f)?.setDuration(150)?.withEndAction {
            outView.visibility = View.GONE
        }?.start()
        if (inView != null) {
            inView.visibility = View.VISIBLE
            inView.alpha = 0f
            inView.scaleX = if (expanded) 0.96f else 0.92f
            inView.scaleY = if (expanded) 0.96f else 0.92f
            inView.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(260).start()
        }

        val anim = ValueAnimator.ofFloat(0f, 1f)
        anim.duration = 340
        anim.interpolator = PathInterpolator(0.2f, 0.85f, 0.25f, 1f)
        anim.addUpdateListener {
            val f = it.animatedValue as Float
            params.width = (startW + (targetW - startW) * f).roundToInt()
            params.height = (startH + (targetH - startH) * f).roundToInt()
            params.y = (startY + (endY - startY) * f).roundToInt()
            islandBg?.cornerRadius = startR + (endR - startR) * f
            try {
                if (root.parent != null) wm.updateViewLayout(root, params)
            } catch (_: Exception) {}
        }
        anim.addListener(object : AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: Animator) {
                sizeAnimator = null
            }
        })
        sizeAnimator = anim
        anim.start()
    }

    private fun currentActionSignature(): String {
        val hasRes = resultText.isNotBlank()
        return "$phase|$paused|$hasRes"
    }

    private fun refreshTexts(ctx: Context) {
        val root = windowRoot ?: return
        // 小岛：只更新小圆图标颜色/符号与极简标签/计时
        val cIcon = root.findViewWithTag<TextView>("island_compact_icon")
        cIcon?.let {
            it.background = pillBg(accentColor(), ctx)
            it.text = when (phase) {
                "done" -> "✓"
                "error" -> "!"
                "stopped" -> "■"
                else -> if (paused) "❚" else "✦"
            }
        }
        val cTimer = root.findViewWithTag<TextView>("island_compact_timer")
        if (phase == "running" && !paused) {
            cTimer?.text = formatClock(currentElapsedMs())
        } else if (phase == "running" && paused) {
            cTimer?.text = "已暂停"
        } else {
            cTimer?.text = badgeLabel()
        }

        // 大岛文字
        root.findViewWithTag<TextView>("island_timer")?.let {
            it.text = if (phase == "running" && !paused) formatClock(currentElapsedMs()) else badgeLabel()
            it.setTextColor(if (phase == "running" && !paused) WHITE_TEXT else badgeColor())
        }
        val eIcon = root.findViewWithTag<TextView>("island_expanded_icon")
        eIcon?.let {
            it.background = pillBg(accentColor(), ctx)
            it.text = when (phase) {
                "done" -> "✓"
                "error" -> "!"
                "stopped" -> "■"
                else -> if (paused) "❚" else "✦"
            }
        }
        root.findViewWithTag<TextView>("island_badge")?.let {
            it.text = badgeLabel()
            it.setTextColor(badgeColor())
        }
        root.findViewWithTag<TextView>("island_title")?.let {
            it.text = when (phase) {
                "done" -> shortStep(resultText.ifBlank { "任务已完成" }, 26)
                "error" -> shortStep(resultText.ifBlank { stepText.ifBlank { "执行出现异常" } }, 26)
                "stopped" -> "任务已停止"
                else -> shortStep(stepText.ifBlank { "正在为你执行任务" }, 24)
            }
        }
        root.findViewWithTag<TextView>("island_body")?.let {
            val body = if (phase == "running") {
                detailText.ifBlank { stepText }
            } else {
                resultText.ifBlank { stepText }
            }
            it.text = if (body.length > 220) body.substring(0, 220) + "…" else body
            it.maxLines = if (phase == "running") 3 else 4
        }

        // 按钮行只在状态签名变化时重建，避免用户点击瞬间按钮被刷新掉
        val sig = currentActionSignature()
        if (sig != actionSignature) {
            actionSignature = sig
            val actionsRow = root.findViewWithTag<LinearLayout>("island_actions")
            if (actionsRow != null) {
                actionsRow.removeAllViews()
                populateActions(ctx, actionsRow)
            }
        }
    }

    // ---------- 小岛（Compact：小米超级岛摘要态） ----------

    private fun buildCompact(ctx: Context): View {
        val root = LinearLayout(ctx)
        root.orientation = LinearLayout.HORIZONTAL
        root.gravity = Gravity.CENTER_VERTICAL
        root.setPadding(dp(ctx, 10f), 0, dp(ctx, 13f), 0)
        root.minimumHeight = compactHeightPx(ctx)
        root.background = null // 背景由外层 islandBox 统一绘制，实现无缝形变

        val icon = makeMiniIcon(ctx, 19f)
        icon.tag = "island_compact_icon"
        root.addView(icon)

        val timer = TextView(ctx)
        timer.tag = "island_compact_timer"
        timer.text = formatClock(currentElapsedMs())
        timer.setTextColor(WHITE_TEXT)
        timer.textSize = 13f
        timer.typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        timer.maxLines = 1
        timer.setPadding(dp(ctx, 7f), 0, 0, 0)
        timer.gravity = Gravity.CENTER
        root.addView(timer)

        attachCompactGestures(root, ctx)
        return root
    }

    private fun attachCompactGestures(view: View, ctx: Context) {
        var downX = 0f
        var downY = 0f
        var moved = false
        var longPressed = false
        var downTime = 0L

        view.setOnTouchListener { v, ev ->
            when (ev.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = ev.rawX
                    downY = ev.rawY
                    downTime = SystemClock.uptimeMillis()
                    moved = false
                    longPressed = false
                    autoCollapseRunnable?.let { mainHandler.removeCallbacks(it) }
                    autoDismissRunnable?.let { mainHandler.removeCallbacks(it) }
                    val lpRunnable = Runnable {
                        longPressed = true
                        Toast.makeText(ctx, "灵动岛已收起（可在设置页重新预览）", Toast.LENGTH_SHORT).show()
                        hideOnMain(ctx.applicationContext)
                    }
                    longPressRunnable = lpRunnable
                    mainHandler.postDelayed(lpRunnable, 650)
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    // 保持灵动岛固定在顶部挖孔居中位置（拖动手势不再允许乱移，保持超级岛形态）
                    if (!moved && (abs(ev.rawX - downX) > dp(ctx, 12f) || abs(ev.rawY - downY) > dp(ctx, 12f))) {
                        moved = true
                        longPressRunnable?.let { mainHandler.removeCallbacks(it) }
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    longPressRunnable?.let { mainHandler.removeCallbacks(it) }
                    val dur = SystemClock.uptimeMillis() - downTime
                    if (!moved && !longPressed && dur < 650) {
                        expanded = true
                        userCollapsed = false
                        renderState(ctx, animateShape = true, animateAppear = false)
                        scheduleAutoCollapse(if (phase == "running") 6000 else 12000)
                    }
                    true
                }
                MotionEvent.ACTION_CANCEL -> {
                    longPressRunnable?.let { mainHandler.removeCallbacks(it) }
                    true
                }
                else -> false
            }
        }
    }

    // ---------- 大岛（Expanded：小米超级岛展开态） ----------

    private fun actionBtn(
        ctx: Context,
        text: String,
        bg: Int,
        fg: Int,
        desc: String? = null,
        onClick: () -> Unit
    ): TextView {
        val tv = TextView(ctx)
        tv.text = text
        tv.setTextColor(fg)
        tv.textSize = 13f
        tv.typeface = Typeface.DEFAULT_BOLD
        tv.gravity = Gravity.CENTER
        if (desc != null) tv.contentDescription = desc
        tv.setPadding(dp(ctx, 16f), dp(ctx, 7f), dp(ctx, 16f), dp(ctx, 7f))
        tv.background = roundBg(bg, 17f, ctx)
        tv.minimumHeight = dp(ctx, 33f)
        val lpBtn = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        )
        lpBtn.setMargins(0, 0, dp(ctx, 10f), 0)
        tv.layoutParams = lpBtn
        tv.setOnClickListener { onClick() }
        return tv
    }

    private fun populateActions(ctx: Context, actions: LinearLayout) {
        if (phase == "running") {
            actions.addView(actionBtn(
                ctx,
                if (paused) "▶ 继续" else "❚❚ 暂停",
                BTN_BG,
                BTN_TEXT
            ) {
                TaskRuntime.isPaused = !TaskRuntime.isPaused
                val newPaused = TaskRuntime.isPaused
                TaskNotifier.updateRunningNotification(ctx, TaskRuntime.lastStepText, newPaused)
                TaskRuntime.emit(mapOf("type" to "pauseChanged", "paused" to newPaused))
                applyUpdateOnMain(ctx, stepText, newPaused, null, "running", null, null, true)
            })
            actions.addView(actionBtn(
                ctx,
                "■ 停止",
                BTN_BG,
                Color.parseColor("#FFFCA5A5"),
                desc = "停止任务"
            ) {
                stepText = "正在停止…"
                refreshTexts(ctx)
                TaskRuntime.emit(
                    mapOf(
                        "type" to "stopTask",
                        "source" to "灵动岛",
                        "token" to TaskRuntime.currentToken
                    )
                )
            })
        } else {
            if (resultText.isNotBlank()) {
                var copied = false
                actions.addView(actionBtn(
                    ctx,
                    "复制结果",
                    BTN_BG,
                    BTN_TEXT
                ) {
                    if (copied) return@actionBtn
                    copied = true
                    copyToClipboard(ctx, resultText)
                    Toast.makeText(ctx, "已复制结果到剪贴板", Toast.LENGTH_SHORT).show()
                    mainHandler.postDelayed({
                        hideOnMain(ctx.applicationContext)
                    }, 850)
                })
            }
            actions.addView(actionBtn(
                ctx,
                "打开对话 ›",
                Color.parseColor("#FFFFFFFF"),
                Color.parseColor("#FF111111")
            ) {
                openChat(ctx)
            })
        }
    }

    private fun buildExpanded(ctx: Context): View {
        val container = LinearLayout(ctx)
        container.orientation = LinearLayout.VERTICAL
        container.setPadding(dp(ctx, 18f), dp(ctx, 10f), dp(ctx, 18f), dp(ctx, 0f))

        // 1) 顶部胶囊行（模仿超级岛大岛上沿：左图标 + 计时 + 标题，右侧收起小箭头）
        val topRow = LinearLayout(ctx)
        topRow.orientation = LinearLayout.HORIZONTAL
        topRow.gravity = Gravity.CENTER_VERTICAL

        val eIcon = makeMiniIcon(ctx, 21f)
        eIcon.tag = "island_expanded_icon"
        topRow.addView(eIcon)

        val timerTv = TextView(ctx)
        timerTv.tag = "island_timer"
        timerTv.text = formatClock(currentElapsedMs())
        timerTv.setTextColor(WHITE_TEXT)
        timerTv.textSize = 14f
        timerTv.typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        timerTv.setPadding(dp(ctx, 8f), 0, dp(ctx, 8f), 0)
        topRow.addView(timerTv)

        val brandTv = TextView(ctx)
        brandTv.text = "随身智能体"
        brandTv.setTextColor(MUTED_TEXT)
        brandTv.textSize = 12.5f
        brandTv.maxLines = 1
        val brandLp = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        topRow.addView(brandTv, brandLp)

        val collapseTv = TextView(ctx)
        collapseTv.text = "⌃"
        collapseTv.contentDescription = "收起灵动岛"
        collapseTv.setTextColor(SUBTLE_TEXT)
        collapseTv.textSize = 20f
        collapseTv.gravity = Gravity.CENTER
        collapseTv.setPadding(dp(ctx, 10f), 0, dp(ctx, 4f), dp(ctx, 4f))
        collapseTv.setOnClickListener { collapseByUser(ctx) }
        topRow.addView(collapseTv)
        container.addView(topRow)

        // 分隔细线（极淡，接近超级岛的深色分区感）
        val divider = View(ctx)
        divider.setBackgroundColor(Color.parseColor("#1AFFFFFF"))
        val divLp = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(ctx, 0.5f))
        divLp.setMargins(0, dp(ctx, 6f), 0, 0)
        container.addView(divider, divLp)

        // 2) 小标签 + 计时状态行
        val metaRow = LinearLayout(ctx)
        metaRow.orientation = LinearLayout.HORIZONTAL
        metaRow.gravity = Gravity.CENTER_VERTICAL
        val badgeTv = TextView(ctx)
        badgeTv.tag = "island_badge"
        badgeTv.text = badgeLabel()
        badgeTv.setTextColor(badgeColor())
        badgeTv.textSize = 12.5f
        badgeTv.typeface = Typeface.DEFAULT_BOLD
        metaRow.addView(badgeTv)
        val metaLp = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        )
        metaLp.setMargins(0, dp(ctx, 10f), 0, 0)
        container.addView(metaRow, metaLp)

        // 3) 主标题（粗体白字）
        val titleTv = TextView(ctx)
        titleTv.tag = "island_title"
        titleTv.setTextColor(WHITE_TEXT)
        titleTv.textSize = 16.5f
        titleTv.typeface = Typeface.DEFAULT_BOLD
        titleTv.maxLines = 1
        titleTv.ellipsize = TextUtils.TruncateAt.END
        val titleLp = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        )
        titleLp.setMargins(0, dp(ctx, 5f), 0, 0)
        container.addView(titleTv, titleLp)

        // 4) 正文 / 结果摘要（克制的 3~4 行）
        val bodyTv = TextView(ctx)
        bodyTv.tag = "island_body"
        bodyTv.setTextColor(SUBTLE_TEXT)
        bodyTv.textSize = 13.5f
        bodyTv.setLineSpacing(dp(ctx, 2.5f).toFloat(), 1.12f)
        bodyTv.minLines = 2
        bodyTv.maxLines = if (phase == "running") 3 else 4
        bodyTv.ellipsize = TextUtils.TruncateAt.END
        val bodyLp = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        )
        bodyLp.setMargins(0, dp(ctx, 6f), 0, 0)
        container.addView(bodyTv, bodyLp)

        // 5) 操作按钮行
        val actions = LinearLayout(ctx)
        actions.tag = "island_actions"
        actions.orientation = LinearLayout.HORIZONTAL
        actions.gravity = Gravity.START or Gravity.CENTER_VERTICAL
        val actLp = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        )
        actLp.setMargins(0, dp(ctx, 12f), 0, 0)
        container.addView(actions, actLp)

        // 6) 底部小横条（小米超级岛标志性视觉元素）
        val handleBox = FrameLayout(ctx)
        val handle = View(ctx)
        handle.background = roundBg(Color.parseColor("#66FFFFFF"), 2f, ctx)
        val hLp = FrameLayout.LayoutParams(dp(ctx, 30f), dp(ctx, 3.5f), Gravity.CENTER_HORIZONTAL)
        hLp.setMargins(0, dp(ctx, 12f), 0, dp(ctx, 8f))
        handleBox.addView(handle, hLp)
        container.addView(handleBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(ctx, 24f)
        ))

        // 大岛整体手势：下滑打开对话（对应超级岛「下拉即用」），点击非按钮区不干扰
        attachExpandedGestures(container, ctx)
        return container
    }

    private fun attachExpandedGestures(view: View, ctx: Context) {
        var downY = 0f
        var downX = 0f
        var pulledDown = false
        view.setOnTouchListener { _, ev ->
            when (ev.action) {
                MotionEvent.ACTION_DOWN -> {
                    downY = ev.rawY
                    downX = ev.rawX
                    pulledDown = false
                    autoCollapseRunnable?.let { mainHandler.removeCallbacks(it) }
                    false // 不消费 DOWN，保证内部按钮可点击
                }
                MotionEvent.ACTION_MOVE -> {
                    val dy = ev.rawY - downY
                    val dx = abs(ev.rawX - downX)
                    if (!pulledDown && dy > dp(ctx, 70f) && dx < dp(ctx, 50f)) {
                        pulledDown = true
                        // 下拉打开对话页查看详情（超级岛「下拉即用」对应本机对话页）
                        openChat(ctx)
                        return@setOnTouchListener true
                    }
                    pulledDown
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    if (!pulledDown) scheduleAutoCollapse(if (phase == "running") 6000 else 10000)
                    pulledDown
                }
                else -> false
            }
        }
    }

    private fun collapseByUser(ctx: Context) {
        userCollapsed = true
        expanded = false
        autoCollapseRunnable?.let { mainHandler.removeCallbacks(it) }
        renderState(ctx, animateShape = true, animateAppear = false)
        if (phase != "running") scheduleAutoDismiss(if (previewHold) 45000 else 18000)
        else if (previewHold) {
            // 预览态收回小岛后继续驻留，方便用户反复点击查看
            schedulePreviewCompactStay()
        }
    }

    private fun schedulePreviewCompactStay() {
        // 预览态小岛保持显示，不自动彻底消失，便于点按测试与截图
        autoDismissRunnable?.let { mainHandler.removeCallbacks(it) }
        autoDismissRunnable = null
    }

    private fun copyToClipboard(ctx: Context, text: String) {
        try {
            val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("pocket_agent_island", text))
        } catch (_: Exception) {
        }
        TaskRuntime.emit(mapOf("type" to "islandCopy", "text" to text))
    }

    private fun openChat(ctx: Context) {
        try {
            val intent = Intent(ctx, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                putExtra("from_dynamic_island", true)
            }
            ctx.startActivity(intent)
        } catch (_: Exception) {
        }
        TaskRuntime.emit(mapOf("type" to "openChat"))
        if (phase == "running") {
            collapseByUser(ctx)
        } else {
            hideOnMain(ctx.applicationContext)
        }
    }
}
