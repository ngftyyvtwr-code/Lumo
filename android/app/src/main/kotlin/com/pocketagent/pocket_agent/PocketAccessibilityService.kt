package com.pocketagent.pocket_agent

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.CopyOnWriteArrayList

/**
 * 无障碍服务：在用户批准工具调用后，读取当前屏幕的节点树并执行点击 / 滑动 / 输入 / 系统操作。
 * 不做后台监听，不主动采集屏幕内容。
 */
class PocketAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: PocketAccessibilityService? = null
            private set

        /** 服务连接/断开序号：Flutter 端用它识别乱序回包，保证 UI 与系统真实状态一致。 */
        @Volatile
        var stateSeq: Long = 0L
            private set

        @Volatile
        var connectedAt: Long = 0L
            private set

        @Volatile
        var lastChangedAt: Long = 0L
            private set

        private val stateListeners = CopyOnWriteArrayList<(Map<String, Any>) -> Unit>()

        /**
         * 系统里无障碍开关的真实状态：既要总开关打开，也要「已启用的服务列表」里包含本服务。
         * 以系统设置为唯一事实来源，不依赖 App 自己的缓存或开关动画。
         */
        fun isEnabledInSystem(ctx: Context): Boolean {
            return try {
                val cr = ctx.contentResolver
                val master = Settings.Secure.getInt(cr, Settings.Secure.ACCESSIBILITY_ENABLED, 1)
                if (master != 1) return false
                val raw = Settings.Secure.getString(
                    cr, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
                ) ?: return false
                val expected = ComponentName(ctx, PocketAccessibilityService::class.java)
                val flat = expected.flattenToString()
                val short = expected.flattenToShortString()
                val shortClass = "." + expected.className.substringAfterLast('.')
                raw.split(':').any { entry ->
                    val s = entry.trim()
                    if (s.equals(flat, true) || s.equals(short, true)) return@any true
                    val cn = ComponentName.unflattenFromString(s) ?: return@any false
                    cn.packageName == expected.packageName &&
                        (cn.className == expected.className || cn.className == shortClass)
                }
            } catch (_: Exception) {
                false
            }
        }

        /** 一次读取系统开关 + 服务绑定状态，避免分开查询时前后不一致。 */
        fun stateSnapshot(ctx: Context): Map<String, Any> = mapOf(
            "enabled" to isEnabledInSystem(ctx),
            "running" to (instance != null),
            "seq" to stateSeq,
            "connectedAt" to connectedAt,
            "changedAt" to lastChangedAt
        )

        fun addStateListener(listener: (Map<String, Any>) -> Unit) {
            if (!stateListeners.contains(listener)) stateListeners.add(listener)
        }

        fun removeStateListener(listener: (Map<String, Any>) -> Unit) {
            stateListeners.remove(listener)
        }

        private fun publishState(ctx: Context) {
            stateSeq += 1
            lastChangedAt = System.currentTimeMillis()
            val snapshot = stateSnapshot(ctx)
            for (listener in stateListeners) {
                try { listener(snapshot) } catch (_: Throwable) {}
            }
        }

        /// 用户最近使用的外部应用（非随身智能体自身）——用于识别「发截图给他那个 / 刚才那个 App」
        @Volatile
        var lastExternalPkg: String = ""
            private set

        @Volatile
        var lastExternalLabel: String = ""
            private set

        private val recentExternalPkgs = ArrayList<String>()
        private val labelCache = HashMap<String, String>()

        @Synchronized
        fun noteExternalPkg(
            pm: android.content.pm.PackageManager?,
            pkg: String?,
            selfPackage: String
        ) {
            if (pm == null || pkg.isNullOrBlank()) return
            val p = pkg.trim()
            if (p == selfPackage || p == "android" || p == "com.android.systemui") return
            lastExternalPkg = p
            val cached = labelCache[p]
            if (!cached.isNullOrEmpty()) {
                lastExternalLabel = cached
            } else {
                try {
                    val lb = pm.getApplicationLabel(pm.getApplicationInfo(p, 0)).toString()
                    labelCache[p] = lb
                    lastExternalLabel = lb
                } catch (_: Exception) {
                    lastExternalLabel = p
                }
            }
            recentExternalPkgs.remove(p)
            recentExternalPkgs.add(0, p)
            while (recentExternalPkgs.size > 10) {
                recentExternalPkgs.removeAt(recentExternalPkgs.size - 1)
            }
        }

        @Synchronized
        fun recentExternalPairs(): List<Pair<String, String>> {
            return recentExternalPkgs.map { it to (labelCache[it] ?: it) }
        }

        private const val MAX_NODES = 120
        private const val MAX_DEPTH = 40
        private const val MAX_TEXT = 80
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        connectedAt = System.currentTimeMillis()
        publishState(this)
        try { noteExternalPkg(packageManager, rootInActiveWindow?.packageName?.toString(), packageName) } catch (_: Exception) {}
        // 系统重建无障碍绑定后，若用户之前开着「手表鼠标」则自动恢复
        WatchMouse.onServiceReady(this)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // 只记录前台窗口的包名变化（用于识别用户上一个外部应用），不读取屏幕文字内容
        if (event?.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            noteExternalPkg(packageManager, event.packageName?.toString(), packageName)
        }
    }

    override fun onInterrupt() {}

    override fun onUnbind(intent: Intent?): Boolean {
        if (instance === this) {
            instance = null
            connectedAt = 0L
            FocusCaptureService.accessibilityLost()
            WatchMouse.shutdown()
            publishState(this)
        }
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        if (instance === this) {
            instance = null
            connectedAt = 0L
            FocusCaptureService.accessibilityLost()
            WatchMouse.shutdown()
            publishState(this)
        }
        super.onDestroy()
    }

    // ---------- 读取屏幕 ----------

    fun dumpScreen(maxText: Int = MAX_TEXT, maxNodes: Int = MAX_NODES): String {
        val out = JSONObject()
        val root = rootInActiveWindow
        out.put("ok", true)
        val pkgNow = root?.packageName?.toString() ?: ""
        noteExternalPkg(packageManager, pkgNow, packageName)
        out.put("package", pkgNow)
        val dm = resources.displayMetrics
        out.put("w", dm.widthPixels)
        out.put("h", dm.heightPixels)
        val arr = JSONArray()
        val count = intArrayOf(0)
        if (root != null) collect(root, arr, count, 0, maxNodes.coerceIn(10, 2000), maxText.coerceIn(20, 30000))
        out.put("nodes", arr)
        out.put("truncated", count[0] >= maxNodes)
        return out.toString()
    }

    private val bankCardRegex = Regex("(?<!\\d)(?:\\d[ -]?){15,18}\\d(?!\\d)")
    private val idCardRegex = Regex("(?<!\\d)\\d{6}(?:19|20)\\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\\d|3[01])\\d{3}[\\dXx](?!\\w)")

    private fun maskSensitive(src: String): String {
        if (src.isEmpty()) return src
        var s = bankCardRegex.replace(src) { m ->
            val digits = m.value.filter { it.isDigit() }
            "****(尾号${digits.takeLast(4)})"
        }
        s = idCardRegex.replace(s) { m ->
            "******(尾号${m.value.takeLast(4)})"
        }
        return s
    }

    /** 轻量目标探测：给定屏幕坐标（为空则找当前输入焦点节点），返回其包名/文字/是否密码框，供普通工具安全闸使用。 */
    fun targetInfo(x: Double?, y: Double?): String {
        val out = JSONObject()
        val root = rootInActiveWindow ?: return out.put("ok", false).put("error", "无活动窗口").toString()
        out.put("pkg", root.packageName?.toString() ?: "")
        val best: AccessibilityNodeInfo?
        if (x != null && y != null) {
            best = findNodeAt(root, x.toFloat(), y.toFloat(), intArrayOf(0), 0)
        } else {
            best = findInputFocus(root, intArrayOf(0))
        }
        if (best == null) {
            out.put("ok", true).put("text", "").put("password", false)
            return out.toString()
        }
        val r = Rect()
        best.getBoundsInScreen(r)
        out.put("ok", true)
        out.put("text", maskSensitive(best.text?.toString()?.trim().orEmpty()))
        out.put("desc", maskSensitive(best.contentDescription?.toString()?.trim().orEmpty()))
        out.put("password", isPasswordNode(best))
        out.put("bounds", JSONArray().put(r.left).put(r.top).put(r.right).put(r.bottom))
        return out.toString()
    }

    private fun isPasswordNode(n: AccessibilityNodeInfo): Boolean {
        var cur: AccessibilityNodeInfo? = n
        var hops = 0
        while (cur != null && hops < 4) {
            if (cur.isPassword) return true
            val hint = if (Build.VERSION.SDK_INT >= 26) (cur.hintText ?: "") else ""
            val d = "${cur.text ?: ""} ${cur.contentDescription ?: ""} $hint"
            if (d.contains("密码") || d.contains("验证码")) return true
            cur = cur.parent
            hops++
        }
        return false
    }

    private fun nodeScore(n: AccessibilityNodeInfo): Int {
        // 越小越优先（更具体的按钮文字优先于外层大容器）
        val r = Rect()
        n.getBoundsInScreen(r)
        val area = (r.width().coerceAtLeast(1)) * (r.height().coerceAtLeast(1))
        val hasText = n.text?.isNotEmpty() == true || n.contentDescription?.isNotEmpty() == true
        return area + (if (hasText) 0 else 50000000)
    }

    private fun findNodeAt(
        node: AccessibilityNodeInfo,
        x: Float,
        y: Float,
        visited: IntArray,
        depth: Int
    ): AccessibilityNodeInfo? {
        if (visited[0] > 3000 || depth > 30) return null
        visited[0]++
        var best: AccessibilityNodeInfo? = null
        var bestScore = Int.MAX_VALUE
        fun consider(n: AccessibilityNodeInfo) {
            val r = Rect()
            n.getBoundsInScreen(r)
            if (!n.isVisibleToUser || r.width() <= 0 || r.height() <= 0) return
            if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) {
                if (n.isPassword || n.isEditable || n.isClickable ||
                    n.text?.isNotEmpty() == true || n.contentDescription?.isNotEmpty() == true
                ) {
                    val sc = nodeScore(n)
                    if (sc < bestScore) {
                        bestScore = sc
                        best = n
                    }
                }
            }
        }
        consider(node)
        for (i in 0 until node.childCount) {
            val c = node.getChild(i) ?: continue
            val sub = findNodeAt(c, x, y, visited, depth + 1)
            if (sub != null) {
                val r = Rect()
                sub.getBoundsInScreen(r)
                val sc = nodeScore(sub)
                if (sc < bestScore) {
                    bestScore = sc
                    best = sub
                }
            }
        }
        return best
    }

    private fun findInputFocus(
        node: AccessibilityNodeInfo,
        visited: IntArray
    ): AccessibilityNodeInfo? {
        if (visited[0] > 3000) return null
        visited[0]++
        if (node.isFocused && node.isEditable) return node
        val f = try { node.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) } catch (_: Exception) { null }
        if (f != null && f.isEditable) return f
        for (i in 0 until node.childCount) {
            val c = node.getChild(i) ?: continue
            val hit = findInputFocus(c, visited)
            if (hit != null) return hit
        }
        return null
    }

    private fun collect(
        node: AccessibilityNodeInfo,
        arr: JSONArray,
        count: IntArray,
        depth: Int,
        maxNodes: Int = MAX_NODES,
        maxText: Int = MAX_TEXT
    ) {
        if (count[0] >= maxNodes || depth > MAX_DEPTH) return

        val rect = Rect()
        node.getBoundsInScreen(rect)
        val text = maskSensitive(node.text?.toString()?.trim().orEmpty())
        val desc = maskSensitive(node.contentDescription?.toString()?.trim().orEmpty())
        val cls = node.className?.toString().orEmpty().substringAfterLast('.')
        val visible = node.isVisibleToUser && rect.width() > 0 && rect.height() > 0
        val meaningful = text.isNotEmpty() || desc.isNotEmpty() ||
            node.isClickable || node.isEditable || node.isScrollable || node.isCheckable

        if (visible && meaningful) {
            val o = JSONObject()
            o.put("i", count[0])
            if (text.isNotEmpty()) o.put("text", text.take(maxText))
            if (desc.isNotEmpty() && desc != text) o.put("desc", desc.take(maxText))
            if (cls.isNotEmpty()) o.put("cls", cls)
            val rid = node.viewIdResourceName
            if (!rid.isNullOrEmpty()) o.put("rid", rid)
            o.put("enabled", node.isEnabled)
            if (node.isClickable) o.put("clickable", true)
            if (node.isEditable) o.put("editable", true)
            if (node.isScrollable) o.put("scrollable", true)
            if (node.isCheckable) o.put("checked", node.isChecked)
            if (node.isSelected) o.put("selected", true)
            o.put(
                "center",
                JSONArray().put((rect.left + rect.right) / 2).put((rect.top + rect.bottom) / 2)
            )
            o.put(
                "bounds",
                JSONArray().put(rect.left).put(rect.top).put(rect.right).put(rect.bottom)
            )
            arr.put(o)
            count[0]++
        }

        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            collect(child, arr, count, depth + 1, maxNodes, maxText)
        }
    }

    // ---------- 查找控件 ----------

    private fun findByText(keyword: String, exact: Boolean): List<AccessibilityNodeInfo> {
        val root = rootInActiveWindow ?: return emptyList()
        val out = ArrayList<AccessibilityNodeInfo>()
        search(root, keyword, exact, out, 0)
        return out
    }

    private fun search(
        node: AccessibilityNodeInfo,
        keyword: String,
        exact: Boolean,
        out: MutableList<AccessibilityNodeInfo>,
        depth: Int
    ) {
        if (out.size >= 12 || depth > MAX_DEPTH) return
        val text = node.text?.toString()?.trim().orEmpty()
        val desc = node.contentDescription?.toString()?.trim().orEmpty()
        val hit = if (exact) {
            text == keyword || desc == keyword
        } else {
            (text.isNotEmpty() && text.contains(keyword, ignoreCase = true)) ||
                (desc.isNotEmpty() && desc.contains(keyword, ignoreCase = true))
        }
        if (hit && node.isVisibleToUser) out.add(node)
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            search(child, keyword, exact, out, depth + 1)
        }
    }

    private fun editableNode(root: AccessibilityNodeInfo?, preferFocused: Boolean): AccessibilityNodeInfo? {
        if (root == null) return null
        var focused: AccessibilityNodeInfo? = null
        var any: AccessibilityNodeInfo? = null
        fun walk(node: AccessibilityNodeInfo, depth: Int) {
            if (depth > MAX_DEPTH || focused != null) return
            if (node.isEditable && node.isVisibleToUser) {
                if (node.isFocused) focused = node
                if (any == null) any = node
            }
            for (i in 0 until node.childCount) {
                val child = node.getChild(i) ?: continue
                walk(child, depth + 1)
            }
        }
        walk(root, 0)
        return if (preferFocused) focused ?: any else any
    }

    // ---------- 动作 ----------

    /// 下发一个手势并等系统回调「已完成 / 已取消」后再回执（超时兜底），
    /// 这样 Skydive 回执里的 ms 是真实耗时，后续动作也不会和上一个手势重叠。
    private fun dispatchAndWait(
        desc: GestureDescription,
        timeoutMs: Long,
        cb: (Boolean, String) -> Unit
    ) {
        val main = Handler(Looper.getMainLooper())
        var replied = false
        fun finish(ok: Boolean, msg: String) {
            if (replied) return
            replied = true
            cb(ok, msg)
        }
        val accepted = try {
            dispatchGesture(desc, object : GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription?) {
                    main.post { finish(true, "") }
                }

                override fun onCancelled(gestureDescription: GestureDescription?) {
                    main.post { finish(false, "手势被系统取消") }
                }
            }, null)
        } catch (e: Exception) {
            finish(false, "dispatchGesture 异常：${e.message}")
            return
        }
        if (!accepted) {
            finish(false, "dispatchGesture 被拒绝（无障碍未开启或已有手势正在执行）")
            return
        }
        main.postDelayed({ finish(false, "手势超时未确认") }, timeoutMs)
    }

    /// 自杀保护：智能体手势若落在随身智能体自身的「停止 / 暂停 / 停止任务」按钮上，直接拦截。
    /// 只作用于无障碍 dispatchGesture 通道（即模型/智能体发出的点击），不影响用户本人手指点击停止。
    private fun isSelfStopLabel(raw: String): Boolean {
        val s = raw.replace(Regex("\\s+"), "")
        return s == "停止" || s == "暂停" || s.startsWith("停止任务")
    }

    private fun findSelfStopControlAt(x: Float, y: Float): String? {
        val roots = ArrayList<AccessibilityNodeInfo>()
        try {
            for (w in windows) {
                val r = try { w.root } catch (_: Exception) { null }
                if (r != null && r.packageName == packageName) roots.add(r)
            }
        } catch (_: Exception) {
        }
        try {
            val active = rootInActiveWindow
            if (active != null && active.packageName == packageName &&
                roots.none { it == active }) {
                roots.add(active)
            }
        } catch (_: Exception) {
        }

        val xi = x.toInt()
        val yi = y.toInt()
        fun scan(n: AccessibilityNodeInfo?, depth: Int): String? {
            if (n == null || depth > 40) return null
            val hit = try {
                if (n.isVisibleToUser) {
                    val r = android.graphics.Rect()
                    n.getBoundsInScreen(r)
                    r.contains(xi, yi) && r.width() > 0 && r.height() > 0
                } else false
            } catch (_: Exception) { false }
            if (hit) {
                val txt = (n.text ?: "").toString().trim()
                val desc = (n.contentDescription ?: "").toString().trim()
                if (isSelfStopLabel(txt) || isSelfStopLabel(desc)) {
                    // 自身或可点击祖先链（最多向上 4 层）属于按钮才拦截
                    var cur: AccessibilityNodeInfo? = n
                    var clickable = false
                    for (up in 0 until 5) {
                        if (cur == null) break
                        if (cur.isClickable) { clickable = true; break }
                        cur = try { cur.parent } catch (_: Exception) { null }
                    }
                    if (clickable) {
                        return txt.ifEmpty { desc.ifEmpty { "停止" } }
                    }
                }
            }
            for (i in 0 until n.childCount) {
                val child = try { n.getChild(i) } catch (_: Exception) { null }
                val res = scan(child, depth + 1)
                if (res != null) return res
            }
            return null
        }

        for (r in roots) {
            val found = scan(r, 0)
            if (found != null) return found
        }
        return null
    }

    fun tapAt(x: Float, y: Float, cb: (String) -> Unit) {
        val guard = findSelfStopControlAt(x, y)
        if (guard != null) {
            val hint = "已拦截自杀点击：坐标(${x.toInt()},${y.toInt()})命中随身智能体自身的「$guard」按钮（说明当前前台仍是随身智能体或悬浮岛而非目标 App）。请勿在随身智能体界面盲点控制区，请先执行 open 打开目标应用并用 shot 确认前台已切换。"
            cb(
                JSONObject()
                    .put("ok", false)
                    .put("x", x)
                    .put("y", y)
                    .put("blockedSelfStop", true)
                    .put("error", hint)
                    .put("msg", hint)
                    .toString()
            )
            return
        }
        TaskRuntime.noteAgentTouch(120L)
        val path = Path().apply { moveTo(x, y) }
        val stroke = GestureDescription.StrokeDescription(path, 0, 60)
        dispatchAndWait(GestureDescription.Builder().addStroke(stroke).build(), 1500) { ok, msg ->
            val res = JSONObject().put("ok", ok).put("x", x).put("y", y)
            if (!ok) res.put("msg", msg)
            cb(res.toString())
        }
    }

    fun swipe(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long, cb: (String) -> Unit) {
        val path = Path().apply {
            moveTo(x1, y1)
            lineTo(x2, y2)
        }
        val dur = durationMs.coerceIn(60L, 5000L)
        val stroke = GestureDescription.StrokeDescription(path, 0, dur)
        dispatchAndWait(GestureDescription.Builder().addStroke(stroke).build(), dur + 1500) { ok, msg ->
            val res = JSONObject().put("ok", ok)
            if (!ok) res.put("msg", msg)
            cb(res.toString())
        }
    }

    /// 长按：在 (x, y) 原地按住 durationMs 毫秒（Skydive DSL 的 press 动词）
    fun press(x: Float, y: Float, durationMs: Long, cb: (String) -> Unit) {
        val guard = findSelfStopControlAt(x, y)
        if (guard != null) {
            val hint = "已拦截自杀长按：坐标(${x.toInt()},${y.toInt()})命中随身智能体自身的「$guard」按钮。请先执行 open 打开目标应用并用 shot 确认前台已切换。"
            cb(
                JSONObject()
                    .put("ok", false)
                    .put("x", x)
                    .put("y", y)
                    .put("blockedSelfStop", true)
                    .put("error", hint)
                    .put("msg", hint)
                    .toString()
            )
            return
        }
        val dur = durationMs.coerceIn(100L, 3000L)
        TaskRuntime.noteAgentTouch(dur)
        val path = Path().apply { moveTo(x, y) }
        val stroke = GestureDescription.StrokeDescription(path, 0, dur)
        dispatchAndWait(GestureDescription.Builder().addStroke(stroke).build(), dur + 1500) { ok, msg ->
            val res = JSONObject().put("ok", ok).put("x", x).put("y", y).put("duration_ms", dur)
            if (!ok) res.put("msg", msg)
            cb(res.toString())
        }
    }

    /// 截图（Android 11+ 系统自带的「无障碍截屏」能力，需要在 accessibility_service_config 里声明
    /// canTakeScreenshot）。不需要 MediaProjection 授权弹窗；系统限制约 1 秒最多截一次。
    /// 原分辨率保存为 JPEG 到应用私有目录 skydive/shots/shot_<ts>.jpg。
    /// [rect] 可选，形如 "x1,y1,x2,y2"（屏幕像素，左上右下）：只保存这块区域（局部放大看手牌/小字）。
    /// 返回 {ok, path, w, h, x, y, full_w, full_h, bytes}：
    /// w/h 是保存下来的图尺寸，x/y 是它在屏幕上的左上角，full_w/full_h 是完整屏幕尺寸。
    fun takeShot(rect: String?, cb: (String) -> Unit) {
        if (Build.VERSION.SDK_INT < 30) {
            cb(
                JSONObject().put("ok", false)
                    .put("error", "Android 11 及以上才支持无障碍截图").toString()
            )
            return
        }
        val main = Handler(Looper.getMainLooper())
        var replied = false
        fun finish(o: JSONObject) {
            if (replied) return
            replied = true
            cb(o.toString())
        }
        try {
            takeScreenshot(
                Display.DEFAULT_DISPLAY,
                mainExecutor,
                object : TakeScreenshotCallback {
                    override fun onSuccess(result: ScreenshotResult) {
                        try {
                            val buffer = result.hardwareBuffer
                            val hw = Bitmap.wrapHardwareBuffer(buffer, result.colorSpace)
                            val bmp = hw?.copy(Bitmap.Config.ARGB_8888, false)
                            buffer.close()
                            if (bmp == null) {
                                finish(JSONObject().put("ok", false).put("error", "截图解码失败"))
                                return
                            }
                            val fullW = bmp.width
                            val fullH = bmp.height
                            var outBmp = bmp
                            var ox = 0
                            var oy = 0
                            if (!rect.isNullOrBlank()) {
                                val parts = rect.split(",").map { it.trim().toIntOrNull() }
                                if (parts.size != 4 || parts.any { it == null }) {
                                    bmp.recycle()
                                    finish(
                                        JSONObject().put("ok", false)
                                            .put("error", "rect 格式应为 (x1,y1,x2,y2) 且都是整数")
                                    )
                                    return
                                }
                                val r1 = parts[0]!!
                                val r2 = parts[1]!!
                                val r3 = parts[2]!!
                                val r4 = parts[3]!!
                                if (r1 < 0 || r2 < 0 || r3 <= r1 || r4 <= r2 ||
                                    r3 > fullW || r4 > fullH
                                ) {
                                    bmp.recycle()
                                    finish(
                                        JSONObject().put("ok", false).put("code", "rect")
                                            .put(
                                                "error",
                                                "rect ($r1,$r2,$r3,$r4) 不合法：需要 0≤x1<x2≤$fullW、0≤y1<y2≤$fullH"
                                            )
                                    )
                                    return
                                }
                                if (r3 - r1 < 16 || r4 - r2 < 16) {
                                    bmp.recycle()
                                    finish(
                                        JSONObject().put("ok", false).put("code", "rect")
                                            .put("error", "rect 太小（至少 16×16 像素）")
                                    )
                                    return
                                }
                                try {
                                    outBmp = Bitmap.createBitmap(bmp, r1, r2, r3 - r1, r4 - r2)
                                    ox = r1
                                    oy = r2
                                    bmp.recycle()
                                } catch (e: Exception) {
                                    bmp.recycle()
                                    finish(
                                        JSONObject().put("ok", false)
                                            .put("error", "截图裁剪失败：${e.message}")
                                    )
                                    return
                                }
                            }
                            val dir = File(filesDir, "skydive/shots")
                            dir.mkdirs()
                            val out = File(dir, "shot_${System.currentTimeMillis()}.jpg")
                            var saved = false
                            FileOutputStream(out).use { fos ->
                                saved = outBmp.compress(Bitmap.CompressFormat.JPEG, 85, fos)
                            }
                            val w = outBmp.width
                            val h = outBmp.height
                            if (outBmp != bmp) outBmp.recycle()
                            if (!saved) {
                                out.delete()
                                finish(JSONObject().put("ok", false).put("error", "截图保存失败"))
                                return
                            }
                            finish(
                                JSONObject().put("ok", true)
                                    .put("path", out.absolutePath)
                                    .put("w", w)
                                    .put("h", h)
                                    .put("x", ox)
                                    .put("y", oy)
                                    .put("full_w", fullW)
                                    .put("full_h", fullH)
                                    .put("bytes", out.length())
                            )
                        } catch (e: Exception) {
                            finish(
                                JSONObject().put("ok", false)
                                    .put("error", "截图异常：${e.message}")
                            )
                        }
                    }

                    override fun onFailure(errorCode: Int) {
                        val msg = when (errorCode) {
                            ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT ->
                                "截图太频繁（系统限制约 1 秒一次），稍后再试"
                            ERROR_TAKE_SCREENSHOT_NO_ACCESSIBILITY_ACCESS ->
                                "无障碍服务没有截图权限：请到 设置 → 无障碍 关掉再重开「随身智能体」加载新配置"
                            ERROR_TAKE_SCREENSHOT_SECURE_WINDOW -> "当前是安全窗口（禁止截图）"
                            ERROR_TAKE_SCREENSHOT_INVALID_DISPLAY -> "无效的显示"
                            else -> "系统拒绝截图（code $errorCode）"
                        }
                        finish(
                            JSONObject().put("ok", false).put("error", msg)
                                .put("code", errorCode)
                        )
                    }
                }
            )
        } catch (e: Exception) {
            finish(JSONObject().put("ok", false).put("error", "截图调用异常：${e.message}"))
            return
        }
        main.postDelayed(
            { finish(JSONObject().put("ok", false).put("error", "截图超时")) }, 6000
        )
    }

    /// 专注模式免投屏读屏：用无障碍截图取一帧 ARGB_8888 位图（不需要系统屏幕共享授权）。
    /// 回调在主线程；失败时 bitmap 为 null，errorCode 含义同 [takeShot] 的错误码（-1 表示调用异常/系统过低）。
    fun takeFocusScreenshot(callback: (Bitmap?, Int) -> Unit) {
        if (Build.VERSION.SDK_INT < 30) {
            callback(null, -1)
            return
        }
        val main = Handler(Looper.getMainLooper())
        val replied = java.util.concurrent.atomic.AtomicBoolean(false)
        fun finish(bmp: Bitmap?, code: Int) {
            if (replied.compareAndSet(false, true)) callback(bmp, code)
        }
        try {
            takeScreenshot(
                Display.DEFAULT_DISPLAY,
                mainExecutor,
                object : TakeScreenshotCallback {
                    override fun onSuccess(result: ScreenshotResult) {
                        var bmp: Bitmap? = null
                        try {
                            val buffer = result.hardwareBuffer
                            val hw = Bitmap.wrapHardwareBuffer(buffer, result.colorSpace)
                            bmp = hw?.copy(Bitmap.Config.ARGB_8888, false)
                            buffer.close()
                        } catch (_: Throwable) {
                            bmp = null
                        }
                        finish(bmp, if (bmp == null) -1 else 0)
                    }

                    override fun onFailure(errorCode: Int) {
                        finish(null, errorCode)
                    }
                }
            )
        } catch (_: Throwable) {
            finish(null, -1)
            return
        }
        main.postDelayed({ finish(null, -2) }, 6000)
    }

    fun describeScreenshotError(errorCode: Int): String = when (errorCode) {
        ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT -> "截图太频繁（系统限制约 1 秒一次）"
        ERROR_TAKE_SCREENSHOT_NO_ACCESSIBILITY_ACCESS -> "无障碍服务没有截图权限，请在系统设置里关闭再重新开启 Lumo 无障碍"
        ERROR_TAKE_SCREENSHOT_SECURE_WINDOW -> "当前页面禁止截图（安全窗口）"
        ERROR_TAKE_SCREENSHOT_INVALID_DISPLAY -> "无效的显示"
        -1 -> "无障碍截图调用失败"
        -2 -> "无障碍截图超时"
        else -> "系统拒绝截图（code $errorCode）"
    }

    /// 系统 / 输入按键（Skydive DSL 的 key 动词与 type 的 then 修饰符）：
    /// BACK / HOME / RECENT 走系统全局动作；ENTER / DEL 作用于当前聚焦的输入框；TAB 不支持。
    fun key(name: String): String {
        val k = name.trim().uppercase()
        when (k) {
            "BACK" -> return JSONObject().put("ok", performGlobalAction(GLOBAL_ACTION_BACK))
                .put("key", k).toString()
            "HOME" -> return JSONObject().put("ok", performGlobalAction(GLOBAL_ACTION_HOME))
                .put("key", k).toString()
            "RECENT", "RECENTS" -> return JSONObject().put("ok", performGlobalAction(GLOBAL_ACTION_RECENTS))
                .put("key", k).toString()
            "ENTER" -> {
                val node = editableNode(rootInActiveWindow, true)
                var ok = false
                if (node != null) {
                    if (Build.VERSION.SDK_INT >= 30) {
                        ok = node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
                    }
                    if (!ok) {
                        val cur = node.text?.toString().orEmpty()
                        val args = Bundle()
                        args.putCharSequence(
                            AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                            cur + "\n"
                        )
                        ok = node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                    }
                }
                val res = JSONObject().put("ok", ok).put("key", k)
                if (!ok) res.put("error", if (node == null) "当前没有聚焦的输入框，无法回车" else "回车失败")
                return res.toString()
            }
            "DEL" -> {
                val node = editableNode(rootInActiveWindow, true)
                var ok = false
                if (node != null) {
                    val cur = node.text?.toString().orEmpty()
                    if (cur.isEmpty()) {
                        ok = true
                    } else {
                        var end = cur.length - 1
                        if (end > 0 && Character.isLowSurrogate(cur[end]) &&
                            Character.isHighSurrogate(cur[end - 1])
                        ) end -= 1
                        val args = Bundle()
                        args.putCharSequence(
                            AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                            cur.substring(0, end)
                        )
                        ok = node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                    }
                }
                val res = JSONObject().put("ok", ok).put("key", k)
                if (!ok) res.put("error", "删除失败：没有可编辑的输入框")
                return res.toString()
            }
            "TAB" -> return JSONObject().put("ok", false)
                .put("error", "当前环境不支持 TAB 键").toString()
            else -> return JSONObject().put("ok", false).put("error", "未知按键：$name").toString()
        }
    }

    /** 判断某节点（或向上最多 4 层祖先）是否属于本 App 的「停止 / 暂停」自杀按钮；不影响第三方 App 的停止按钮。 */
    private fun isSelfStopNode(node: AccessibilityNodeInfo?): Boolean {
        var cur = node
        var guard = 0
        while (cur != null && guard < 5) {
            try {
                if (cur.packageName?.toString() == packageName) {
                    val t = cur.text?.toString()?.trim() ?: ""
                    val d = cur.contentDescription?.toString()?.trim() ?: ""
                    if (isSelfStopLabel(t) || isSelfStopLabel(d)) return true
                }
            } catch (_: Exception) {
            }
            cur = try { cur.parent } catch (_: Exception) { null }
            guard++
        }
        return false
    }

    fun tapText(keyword: String, exact: Boolean): String {
        if (keyword.trim().isEmpty()) {
            return JSONObject().put("ok", false).put("error", "text 不能为空").toString()
        }
        val nodes = findByText(keyword.trim(), exact)
        if (nodes.isEmpty()) {
            return JSONObject().put("ok", false)
                .put("error", "屏幕上没有找到文字「$keyword」").toString()
        }
        // 防自杀硬熔断：过滤掉本 App 自身的停止/暂停控件，绝不 performAction / 盲点手势到它
        val safeNodes = nodes.filter { !isSelfStopNode(it) }
        if (safeNodes.isEmpty()) {
            return JSONObject().put("ok", false)
                .put("blockedSelfStop", true)
                .put("error", "已拦截自杀点击：文字「$keyword」指向随身智能体自身的停止/暂停按钮。请先用 open 打开目标应用并用 shot 确认前台已切换。")
                .put("msg", "已拦截自杀点击（$keyword）")
                .toString()
        }
        TaskRuntime.noteAgentTouch(250L)
        var clicked = false
        var used: AccessibilityNodeInfo? = null
        for (n in safeNodes) {
            used = n
            var cur: AccessibilityNodeInfo? = n
            var guard = 0
            while (cur != null && guard < 8) {
                if (cur.isClickable && cur.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                    clicked = true
                    break
                }
                cur = cur.parent
                guard++
            }
            if (clicked) break
        }
        var by = "node"
        if (!clicked && used != null) {
            val r = Rect()
            used.getBoundsInScreen(r)
            if (!r.isEmpty) {
                val path = Path().apply { moveTo(((r.left + r.right) / 2).toFloat(), ((r.top + r.bottom) / 2).toFloat()) }
                clicked = dispatchGesture(
                    GestureDescription.Builder()
                        .addStroke(GestureDescription.StrokeDescription(path, 0, 60))
                        .build(),
                    null, null
                )
                by = "gesture"
            }
        }
        val res = JSONObject().put("ok", clicked)
        res.put("matched", used?.text?.toString() ?: used?.contentDescription?.toString() ?: "")
        res.put("by", by)
        if (!clicked) res.put("error", "找到了文字「$keyword」但无法点击")
        return res.toString()
    }

    fun inputText(text: String): String {
        var target = editableNode(rootInActiveWindow, true)
        if (target == null) {
            return JSONObject().put("ok", false)
                .put("error", "屏幕上没有找到输入框，请先点击要输入的位置").toString()
        }
        val args = Bundle()
        args.putCharSequence(
            AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
            text
        )
        val direct = target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
        if (direct) {
            return JSONObject().put("ok", true).put("method", "set_text").toString()
        }

        // 兜底：剪贴板 + 粘贴（完成后恢复原剪贴板内容）
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val prevClip = try {
            cm.primaryClip?.let { old ->
                if (old.itemCount > 0) old.getItemAt(0)?.coerceToText(this)?.toString() else null
            }
        } catch (_: Exception) {
            null
        }
        try {
            cm.setPrimaryClip(ClipData.newPlainText("pocket_agent", text))
        } catch (_: Exception) {
        }
        target.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        val pasted = target.performAction(AccessibilityNodeInfo.ACTION_PASTE)
        if (prevClip != null) {
            Handler(Looper.getMainLooper()).postDelayed({
                try {
                    cm.setPrimaryClip(ClipData.newPlainText("pocket_agent", prevClip))
                } catch (_: Exception) {
                }
            }, 300)
        }
        return JSONObject().put("ok", pasted).put("method", "paste")
            .let { if (pasted) it else it.put("error", "输入框不支持直接设值") }
            .toString()
    }

    /** 在当前前台窗口的 EditText 内执行 ACTION_PASTE（由前台目标 App 自己读取剪贴板，规避 Android 10+ 后台读剪贴板限制） */
    fun pasteClipboard(): String {
        val root = rootInActiveWindow
            ?: return JSONObject().put("ok", false).put("error", "无活动窗口").toString()
        val list = mutableListOf<AccessibilityNodeInfo>()
        fun collect(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null || depth > MAX_DEPTH) return
            if (node.isEditable && node.isVisibleToUser) list.add(node)
            for (i in 0 until node.childCount) collect(node.getChild(i), depth + 1)
        }
        collect(root, 0)
        val attempts = org.json.JSONArray()
        for (target in list) {
            try {
                target.refresh()
                val focusOk = target.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                val pasteOk = target.performAction(AccessibilityNodeInfo.ACTION_PASTE)
                target.refresh()
                val txt = target.text?.toString() ?: ""
                attempts.put(
                    JSONObject().put("focus", focusOk).put("paste", pasteOk)
                        .put("textLen", txt.length).put("bounds", targetRect(target).toString())
                )
                if (txt.trim().isNotEmpty()) {
                    return JSONObject().put("ok", true).put("text", txt)
                        .put("attempts", attempts).toString()
                }
            } catch (e: Exception) {
                attempts.put(JSONObject().put("err", e.message ?: ""))
            }
        }
        return JSONObject().put("ok", false)
            .put("error", "所有可编辑节点粘贴后为空，共 ${list.size} 个候选")
            .put("attempts", attempts).toString()
    }

    /** 清空当前窗口输入框内容（读取粘贴全文后恢复干净草稿框） */
    fun clearInputText(): String {
        var anyOk = false
        var lastCount = 0
        for (pass in 0 until 2) {
            val root = rootInActiveWindow ?: return JSONObject().put("ok", false).toString()
            val list = mutableListOf<AccessibilityNodeInfo>()
            fun collect(node: AccessibilityNodeInfo?, depth: Int) {
                if (node == null || depth > MAX_DEPTH) return
                if (node.isEditable && node.isVisibleToUser) list.add(node)
                for (i in 0 until node.childCount) collect(node.getChild(i), depth + 1)
            }
            collect(root, 0)
            lastCount = list.size
            for (target in list) {
                val args = Bundle()
                args.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, "")
                target.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                if (target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) anyOk = true
                // Compose 焦点刚切换时偶发 setText("") 不落库：再选中全文后删一次兜底
                if (!target.text.isNullOrEmpty()) {
                    val sel = Bundle()
                    sel.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 0)
                    sel.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, target.text.length)
                    target.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, sel)
                    target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                }
            }
            if (pass == 0) {
                try { Thread.sleep(180) } catch (_: InterruptedException) {}
            }
        }
        return JSONObject().put("ok", anyOk || lastCount == 0).put("count", lastCount).toString()
    }

    private fun targetRect(node: AccessibilityNodeInfo): android.graphics.Rect {
        val r = android.graphics.Rect()
        node.getBoundsInScreen(r)
        return r
    }

    fun globalAction(action: String): String {
        val code = when (action.trim().lowercase()) {
            "back" -> GLOBAL_ACTION_BACK
            "home" -> GLOBAL_ACTION_HOME
            "recents", "recent" -> GLOBAL_ACTION_RECENTS
            "notifications", "notification", "shade" -> GLOBAL_ACTION_NOTIFICATIONS
            else -> -1
        }
        if (code < 0) {
            return JSONObject().put("ok", false)
                .put("error", "未知操作：$action（可选 back / home / recents / notifications）")
                .toString()
        }
        val ok = performGlobalAction(code)
        return JSONObject().put("ok", ok).put("action", action).toString()
    }

    fun openApp(query: String, noReset: Boolean = false, allowSelf: Boolean = true): String {
        val resolved = JSONObject(
            resolveLaunchApp(packageManager, packageName, query, allowSelf)
        )
        if (resolved.optBoolean("ok") != true) return resolved.toString()
        val pkg = resolved.optString("package")
        val label = resolved.optString("label")
        val cls = resolved.optString("activity")
        return try {
            val intent = if (cls.isNotEmpty()) {
                Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                    .setComponent(android.content.ComponentName(pkg, cls))
            } else {
                packageManager.getLaunchIntentForPackage(pkg) ?: Intent(Intent.ACTION_MAIN)
                    .addCategory(Intent.CATEGORY_LAUNCHER).setPackage(pkg)
            }
            intent.addFlags(
                if (noReset) Intent.FLAG_ACTIVITY_NEW_TASK
                else Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
            )
            startActivity(intent)
            JSONObject().put("ok", true).put("package", pkg).put("label", label).toString()
        } catch (e: Exception) {
            JSONObject().put("ok", false).put("error", "打开失败：${e.message}").toString()
        }
    }
}

/**
 * 精确优先、歧义拒绝的应用解析（供跳转守卫预先拿包名，绝不打开无关 App）。
 * 匹配优先级：精确包名 → label 完全相等 → label 前缀唯一/最短 → 包名末段唯一 → label 包含（仅唯一命中）。
 * 若「包含」匹配到多个不同应用，返回 ambiguous + 候选列表，绝不盲目打开列表里的第一个！
 */
@Suppress("DEPRECATION")
fun resolveLaunchApp(
    pm: android.content.pm.PackageManager,
    selfPackage: String,
    query: String,
    allowSelf: Boolean = false
): String {
    val q = query.trim()
    if (q.isEmpty()) {
        return JSONObject().put("ok", false).put("error", "app 不能为空").toString()
    }
    // 收集桌面可启动应用（按包名去重）
    data class Entry(val pkg: String, val cls: String, val label: String)
    val entries = LinkedHashMap<String, Entry>()
    try {
        val main = Intent(Intent.ACTION_MAIN, null).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = pm.queryIntentActivities(main, 0)
        for (ri in apps) {
            val p = ri.activityInfo?.packageName ?: continue
            if (!allowSelf && p == selfPackage) continue
            if (entries.containsKey(p)) continue
            val lb = try { ri.loadLabel(pm).toString() } catch (_: Exception) { p }
            entries[p] = Entry(p, ri.activityInfo.name ?: "", lb)
        }
    } catch (_: Exception) {}

    fun toOk(e: Entry): String = JSONObject()
        .put("ok", true).put("package", e.pkg).put("label", e.label)
        .put("activity", e.cls).toString()

    fun ambiguous(cands: List<Entry>): String {
        val arr = org.json.JSONArray()
        cands.take(6).forEach {
            arr.put(JSONObject().put("package", it.pkg).put("label", it.label))
        }
        val names = cands.take(5).joinToString("、") { it.label }
        return JSONObject().put("ok", false).put("ambiguous", true)
            .put("error", "名称「$q」匹配到多个应用（$names 等），请写完整的应用名或包名，不要只写宽泛词语")
            .put("candidates", arr).toString()
    }

    // 1) 精确包名（含点号或已在 launcher 列表中的包名）
    if (entries.containsKey(q)) return toOk(entries[q]!!)
    if (q.contains('.')) {
        val hitByPkg = entries.values.firstOrNull { it.pkg.equals(q, ignoreCase = true) }
        if (hitByPkg != null) return toOk(hitByPkg)
        try {
            val launch = pm.getLaunchIntentForPackage(q)
            if (launch != null && (allowSelf || q != selfPackage)) {
                val lb = try { pm.getApplicationLabel(pm.getApplicationInfo(q, 0)).toString() } catch (_: Exception) { q }
                return JSONObject().put("ok", true).put("package", q).put("label", lb)
                    .put("activity", launch.component?.className ?: "").toString()
            }
        } catch (_: Exception) {}
    }

    // 2) label 完全相等（忽略大小写）
    val exactLabel = entries.values.filter { it.label.trim().equals(q, ignoreCase = true) }
    if (exactLabel.isNotEmpty()) return toOk(exactLabel.first())

    // 3) label 前缀匹配（q 长度 ≥ 2）：唯一或取最短名
    if (q.length >= 2) {
        val prefix = entries.values.filter { it.label.startsWith(q, ignoreCase = true) }
        if (prefix.size == 1) return toOk(prefix.first())
        if (prefix.size > 1) return toOk(prefix.sortedBy { it.label.length }.first())
    }

    // 4) 包名末段精确相等（q 长度 ≥ 3，如 hlddz）
    if (q.length >= 3) {
        val seg = entries.values.filter { it.pkg.substringAfterLast('.').equals(q, ignoreCase = true) }
        if (seg.size == 1) return toOk(seg.first())
    }

    // 5) label 包含匹配（仅 q 长度 ≥ 2）：必须唯一，多个则拒绝并返回候选
    if (q.length >= 2) {
        val containsLabel = entries.values.filter { it.label.contains(q, ignoreCase = true) }
        if (containsLabel.size == 1) return toOk(containsLabel.first())
        if (containsLabel.size > 1) return ambiguous(containsLabel)
    }

    // 6) 包名包含匹配（仅 q 长度 ≥ 5）：必须唯一
    if (q.length >= 5) {
        val containsPkg = entries.values.filter { it.pkg.lowercase().contains(q.lowercase()) }
        if (containsPkg.size == 1) return toOk(containsPkg.first())
        if (containsPkg.size > 1) return ambiguous(containsPkg)
    }

    return JSONObject().put("ok", false).put("error", "未找到应用「$query」").toString()
}

fun foregroundInfoJson(pm: android.content.pm.PackageManager?, selfPackage: String, currentPkg: String?): String {
    val arr = org.json.JSONArray()
    PocketAccessibilityService.recentExternalPairs().take(6).forEach { (p, lb) ->
        arr.put(JSONObject().put("package", p).put("label", lb))
    }
    return JSONObject()
        .put("ok", true)
        .put("current", currentPkg ?: "")
        .put("lastExternalPkg", PocketAccessibilityService.lastExternalPkg)
        .put("lastExternalLabel", PocketAccessibilityService.lastExternalLabel)
        .put("recentExternal", arr)
        .toString()
}
