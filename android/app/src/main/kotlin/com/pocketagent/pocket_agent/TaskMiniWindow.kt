package com.pocketagent.pocket_agent

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView

/** 用户主动启用的任务悬浮小窗；HyperIsland 仍由系统通知接口单独呈现。 */
internal object TaskMiniWindow {
    private const val PREFS = "lumo_task_mini_window"
    private const val MIN_WIDTH_DP = 240
    private const val MIN_HEIGHT_DP = 168
    private const val COLLAPSED_WIDTH_DP = 190
    private const val COLLAPSED_HEIGHT_DP = 64

    private var appContext: Context? = null
    private var windowManager: WindowManager? = null
    private var window: LinearLayout? = null
    private var layoutParams: WindowManager.LayoutParams? = null
    private var titleView: TextView? = null
    private var statusView: TextView? = null
    private var bodyView: LinearLayout? = null
    private var actionRow: LinearLayout? = null
    private var resizeView: TextView? = null
    private var collapseButton: TextView? = null
    private var progressView: ProgressBar? = null
    private var collapsed = false
    private var paused = false
    private var status = "任务运行中"
    private var expandedWidth = 300
    private var expandedHeight = 220

    @Synchronized
    fun showOrUpdate(context: Context, text: String, isPaused: Boolean): Boolean {
        val ctx = context.applicationContext
        if (!Settings.canDrawOverlays(ctx)) {
            hide(ctx)
            return false
        }
        appContext = ctx
        paused = isPaused
        status = text.take(120).ifBlank { "任务运行中" }
        if (window == null && !build(ctx)) return false
        render()
        return true
    }

    @Synchronized
    fun hide(context: Context? = appContext) {
        try {
            val root = window
            val wm = windowManager ?: context?.getSystemService(Context.WINDOW_SERVICE) as? WindowManager
            if (root != null && wm != null) wm.removeViewImmediate(root)
        } catch (_: Exception) {
        }
        window = null
        layoutParams = null
        titleView = null
        statusView = null
        bodyView = null
        actionRow = null
        resizeView = null
        collapseButton = null
        progressView = null
        windowManager = null
        appContext = context?.applicationContext
    }

    private fun build(context: Context): Boolean {
        val wm = context.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return false
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        collapsed = prefs.getBoolean("collapsed", false)
        expandedWidth = prefs.getInt("width", dp(context, 300))
            .coerceIn(dp(context, MIN_WIDTH_DP), maxOf(dp(context, MIN_WIDTH_DP), screenWidth(context) - dp(context, 24)))
        expandedHeight = prefs.getInt("height", dp(context, 220))
            .coerceIn(dp(context, MIN_HEIGHT_DP), maxOf(dp(context, MIN_HEIGHT_DP), screenHeight(context) - dp(context, 96)))

        val params = WindowManager.LayoutParams(
            if (collapsed) dp(context, COLLAPSED_WIDTH_DP) else expandedWidth,
            if (collapsed) dp(context, COLLAPSED_HEIGHT_DP) else expandedHeight,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = prefs.getInt("x", dp(context, 18))
            y = prefs.getInt("y", dp(context, 150))
        }

        val root = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(context, 12), dp(context, 8), dp(context, 12), dp(context, 8))
            background = rounded(context, Color.rgb(25, 34, 48), dp(context, 18), Color.rgb(92, 117, 150))
            elevation = dp(context, 12).toFloat()
        }
        val header = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val title = TextView(context).apply {
            text = "Lumo · 任务"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            maxLines = 1
            contentDescription = "拖动任务小窗"
        }
        val collapse = controlText(context, "收起", "收起任务小窗")
        header.addView(title, LinearLayout.LayoutParams(0, dp(context, 42), 1f))
        header.addView(collapse, LinearLayout.LayoutParams(dp(context, 58), dp(context, 40)))
        root.addView(header, LinearLayout.LayoutParams(-1, dp(context, 44)))

        val body = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(context, 2), dp(context, 4), dp(context, 2), 0)
        }
        val statusLabel = TextView(context).apply {
            setTextColor(Color.rgb(226, 233, 243))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            maxLines = 2
            ellipsize = android.text.TextUtils.TruncateAt.END
            contentDescription = "当前任务进度"
        }
        val progress = ProgressBar(context, null, android.R.attr.progressBarStyleHorizontal).apply {
            isIndeterminate = true
            contentDescription = "任务正在运行"
        }
        val actions = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val resize = TextView(context).apply {
            text = "↘ 拖动缩放"
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
            setTextColor(Color.rgb(179, 198, 221))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            contentDescription = "拖动以调整任务小窗大小"
        }
        body.addView(statusLabel, LinearLayout.LayoutParams(-1, 0, 1f))
        body.addView(progress, LinearLayout.LayoutParams(-1, dp(context, 8)))
        body.addView(actions, LinearLayout.LayoutParams(-1, dp(context, 48)))
        body.addView(resize, LinearLayout.LayoutParams(-1, dp(context, 32)))
        root.addView(body, LinearLayout.LayoutParams(-1, 0, 1f))

        collapse.setOnClickListener { toggleCollapsed() }
        installDrag(title)
        installResize(resize)
        windowManager = wm
        layoutParams = params
        window = root
        titleView = title
        statusView = statusLabel
        bodyView = body
        actionRow = actions
        resizeView = resize
        collapseButton = collapse
        progressView = progress
        try {
            wm.addView(root, params)
        } catch (e: Exception) {
            android.util.Log.e(
                "TaskMiniWindow",
                "window attach failed (${e.javaClass.simpleName})"
            )
            hide(context)
            return false
        }
        return true
    }

    private fun render() {
        val context = appContext ?: return
        val params = layoutParams ?: return
        val root = window ?: return
        val title = titleView ?: return
        val body = bodyView ?: return
        val collapse = collapseButton ?: return
        val isApproval = TaskRuntime.pendingApprovalId.isNotEmpty()

        title.text = if (collapsed) {
            if (paused) "Lumo · 已暂停" else if (isApproval) "Lumo · 等待确认" else "Lumo · 任务运行中"
        } else {
            "Lumo · 任务"
        }
        statusView?.text = when {
            isApproval -> "等待你确认一项操作"
            else -> status
        }
        collapse.text = if (collapsed) "展开" else "收起"
        collapse.contentDescription = if (collapsed) "恢复任务小窗" else "收起任务小窗"
        body.visibility = if (collapsed) View.GONE else View.VISIBLE
        progressView?.visibility = if (paused || isApproval) View.GONE else View.VISIBLE

        actionRow?.removeAllViews()
        if (isApproval) {
            addAction(context, "允许", Color.rgb(35, 119, 78)) {
                sendAction(context, TaskNotifier.ACTION_APPROVAL_CHOICE, mapOf(
                    "approvalId" to TaskRuntime.pendingApprovalId,
                    "choice" to "allow",
                    "token" to TaskRuntime.currentToken,
                ))
            }
            addAction(context, "拒绝", Color.rgb(148, 63, 67)) {
                sendAction(context, TaskNotifier.ACTION_APPROVAL_CHOICE, mapOf(
                    "approvalId" to TaskRuntime.pendingApprovalId,
                    "choice" to "deny",
                    "token" to TaskRuntime.currentToken,
                ))
            }
        } else {
            addAction(context, if (paused) "继续" else "暂停", Color.rgb(52, 88, 137)) {
                sendAction(context, TaskNotifier.ACTION_TOGGLE_PAUSE, mapOf("token" to TaskRuntime.currentToken))
            }
        }
        addAction(context, "停止", Color.rgb(117, 54, 62)) {
            sendAction(context, TaskNotifier.ACTION_STOP_TASK, mapOf("token" to TaskRuntime.currentToken))
        }

        params.width = if (collapsed) dp(context, COLLAPSED_WIDTH_DP) else expandedWidth
        params.height = if (collapsed) dp(context, COLLAPSED_HEIGHT_DP) else expandedHeight
        clampPosition(context, params)
        try {
            windowManager?.updateViewLayout(root, params)
        } catch (_: Exception) {
        }
    }

    private fun addAction(context: Context, label: String, color: Int, action: () -> Unit) {
        val button = controlText(context, label, label).apply {
            background = rounded(context, color, dp(context, 10), color)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setOnClickListener { action() }
        }
        val lp = LinearLayout.LayoutParams(0, dp(context, 42), 1f).apply {
            marginStart = dp(context, 3)
            marginEnd = dp(context, 3)
        }
        actionRow?.addView(button, lp)
    }

    private fun installDrag(handle: View) {
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        handle.setOnTouchListener { _, event ->
            val params = layoutParams ?: return@setOnTouchListener false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.rawX
                    downY = event.rawY
                    startX = params.x
                    startY = params.y
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    params.x = startX + (event.rawX - downX).toInt()
                    params.y = startY + (event.rawY - downY).toInt()
                    appContext?.let { clampPosition(it, params) }
                    updateWindowLayout()
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    persistLayout()
                    true
                }
                else -> true
            }
        }
    }

    private fun installResize(handle: View) {
        var downX = 0f
        var downY = 0f
        var startWidth = 0
        var startHeight = 0
        handle.setOnTouchListener { _, event ->
            val params = layoutParams ?: return@setOnTouchListener false
            val context = appContext ?: return@setOnTouchListener false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.rawX
                    downY = event.rawY
                    startWidth = params.width
                    startHeight = params.height
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    params.width = (startWidth + (event.rawX - downX).toInt())
                        .coerceIn(dp(context, MIN_WIDTH_DP), maxOf(dp(context, MIN_WIDTH_DP), screenWidth(context) - dp(context, 24)))
                    params.height = (startHeight + (event.rawY - downY).toInt())
                        .coerceIn(dp(context, MIN_HEIGHT_DP), maxOf(dp(context, MIN_HEIGHT_DP), screenHeight(context) - dp(context, 96)))
                    expandedWidth = params.width
                    expandedHeight = params.height
                    updateWindowLayout()
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    persistLayout()
                    true
                }
                else -> true
            }
        }
    }

    private fun toggleCollapsed() {
        val params = layoutParams ?: return
        if (appContext == null) return
        if (!collapsed) {
            expandedWidth = params.width
            expandedHeight = params.height
        }
        collapsed = !collapsed
        render()
        persistLayout()
    }

    private fun sendAction(context: Context, action: String, extras: Map<String, String>) {
        val intent = Intent(context, ControlActionReceiver::class.java).apply {
            this.action = action
            putExtra("source", "任务小窗")
            extras.forEach { (key, value) -> putExtra(key, value) }
        }
        try {
            context.sendBroadcast(intent)
        } catch (e: Exception) {
            android.util.Log.e(
                "TaskMiniWindow",
                "control broadcast failed (${e.javaClass.simpleName})"
            )
        }
    }

    private fun updateWindowLayout() {
        try {
            val root = window ?: return
            val params = layoutParams ?: return
            windowManager?.updateViewLayout(root, params)
        } catch (_: Exception) {
        }
    }

    private fun persistLayout() {
        val context = appContext ?: return
        val params = layoutParams ?: return
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putInt("x", params.x)
            .putInt("y", params.y)
            .putInt("width", expandedWidth)
            .putInt("height", expandedHeight)
            .putBoolean("collapsed", collapsed)
            .apply()
    }

    private fun clampPosition(context: Context, params: WindowManager.LayoutParams) {
        params.x = params.x.coerceIn(0, maxOf(0, screenWidth(context) - params.width))
        params.y = params.y.coerceIn(0, maxOf(0, screenHeight(context) - params.height))
    }

    private fun screenWidth(context: Context): Int = context.resources.displayMetrics.widthPixels
    private fun screenHeight(context: Context): Int = context.resources.displayMetrics.heightPixels

    private fun dp(context: Context, value: Int): Int = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP,
        value.toFloat(),
        context.resources.displayMetrics,
    ).toInt()

    private fun rounded(context: Context, fill: Int, radius: Int, stroke: Int): GradientDrawable =
        GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = radius.toFloat()
            setColor(fill)
            setStroke(dp(context, 1), stroke)
        }

    private fun controlText(context: Context, label: String, description: String): TextView =
        TextView(context).apply {
            text = label
            gravity = Gravity.CENTER
            minHeight = dp(context, 40)
            setPadding(dp(context, 6), 0, dp(context, 6), 0)
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            background = rounded(context, Color.rgb(52, 66, 86), dp(context, 10), Color.rgb(83, 103, 130))
            isClickable = true
            isFocusable = true
            contentDescription = description
        }
}
