package com.pocketagent.pocket_agent

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import java.util.concurrent.Semaphore
import kotlin.concurrent.thread

/**
 * 手表鼠标（腕上触控板）：把手机变成「被手表遥控的鼠标」。
 *
 * 手机端在屏幕上画一个无障碍悬浮光标（不需要悬浮窗权限，跟着无障碍服务走），
 * 并开一个局域网 HTTP 服务：
 *   GET  /        手表浏览器打开的触控板网页（滑动=移动光标，轻点=左键，长按=长按）
 *   GET  /status  当前状态（端口、光标坐标、本机 IP、灵敏度…）
 *   POST /cmd     JSON 指令：{op: move|click|longpress|dblclick|scroll|back|home|recents|show|hide, dx, dy}
 *   浏览器先输入手机端显示的本次配对码。停止或重连后旧码失效。
 *
 * 点击/滑动通过无障碍 dispatchGesture 在光标位置下发，所以能操作任意 App。
 */
object WatchMouse {
    const val PORT = 18765
    private const val PREFS = "pocket_watch_mouse"

    private val main = Handler(Looper.getMainLooper())

    @Volatile private var running = false
    @Volatile private var server: ServerSocket? = null
    @Volatile private var svcRef: AccessibilityService? = null
    @Volatile private var appCtx: Context? = null

    @Volatile private var cx = 0f
    @Volatile private var cy = 0f
    @Volatile private var visible = false
    /** 专注模式要求禁用悬浮窗时置真：隐藏光标并阻止任何指令再次显示它。 */
    @Volatile private var focusOverlaySuppressed = false

    private var cursorView: View? = null
    private var cursorWm: WindowManager? = null
    private var lp: WindowManager.LayoutParams? = null
    private var cursorSizePx = 0

    private var sizeDp = 36f
    private var speed = 1.5f
    @Volatile private var lastError = ""
    @Volatile private var browserCode = ""
    private val clients = Semaphore(6)
    private val random = SecureRandom()
    private val dismissCursor = Runnable { hideCursorOnMain() }
    private fun refreshCursorTimeout() {
        main.removeCallbacks(dismissCursor)
        if (visible) main.postDelayed(dismissCursor, 15_000L)
    }

    /** 指令默认有效期：超过这个时长的触控/控制指令视为过期，直接拦截。 */
    private const val DEFAULT_TTL_MS = 1500L
    private const val MAIN_EXEC_TIMEOUT_MS = 600L

    /** 按客户端会话(sid)隔离的指令序号，重复/乱序的旧指令会被拦截（防重复执行与回放）。 */
    private val lastSeqBySession =
        java.util.concurrent.ConcurrentHashMap<String, java.util.concurrent.atomic.AtomicLong>()

    /** 触控代次：每次「取消触控」都会 +1，已排队但还没执行的旧触控动作随即作废。 */
    private val touchEpoch = java.util.concurrent.atomic.AtomicLong(0L)
    private val pendingTouch = java.util.concurrent.CopyOnWriteArrayList<Runnable>()
    @Volatile private var cancelledTouches = 0L

    private fun cancelPendingTouches(): Int {
        touchEpoch.incrementAndGet()
        var n = 0
        for (r in pendingTouch) {
            main.removeCallbacks(r)
            pendingTouch.remove(r)
            n++
        }
        cancelledTouches += n
        return n
    }

    /** 可被「取消触控」撤销的延迟动作（例如双击的第二下）。 */
    private fun scheduleTouch(delayMs: Long, action: () -> Unit) {
        val epoch = touchEpoch.get()
        lateinit var r: Runnable
        r = Runnable {
            pendingTouch.remove(r)
            if (touchEpoch.get() != epoch) return@Runnable
            action()
        }
        pendingTouch.add(r)
        main.postDelayed(r, delayMs)
    }

    /**
     * 把动作投递到主线程并等待它真正执行。
     * 超时返回 false，且超时后迟到的动作不会再执行（不会出现「回执已超时/已取消，动作却晚到落地」）。
     */
    private fun runOnMain(timeoutMs: Long, block: () -> Unit): Boolean {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
            return true
        }
        val latch = java.util.concurrent.CountDownLatch(1)
        val abandoned = java.util.concurrent.atomic.AtomicBoolean(false)
        main.post {
            try {
                if (!abandoned.get()) block()
            } finally {
                latch.countDown()
            }
        }
        val done = try {
            latch.await(timeoutMs, java.util.concurrent.TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            false
        }
        if (!done) abandoned.set(true)
        return done
    }

    private fun resetCommandState() {
        lastSeqBySession.clear()
        cancelPendingTouches()
    }

    // ---------- 对外（MethodChannel / HTTP）入口 ----------

    /** 启动时不创建光标。只有用户操作或明确请求显示时才添加窗口。 */
    fun start(ctx: Context): String {
        appCtx = ctx.applicationContext
        val svc = PocketAccessibilityService.instance
        if (svc == null) {
            return JSONObject().put("ok", false).put("running", false)
                .put("error", "无障碍服务未连接：请到 系统设置 → 无障碍 开启「Lumo · 屏幕操作」").toString()
        }
        if (svcRef !== svc && running) stopInternal()
        svcRef = svc
        loadPrefs(ctx)
        if (!running) {
            try {
                val ss = ServerSocket()
                ss.reuseAddress = true
                server = ss
                ss.bind(InetSocketAddress(PORT))
                browserCode = (100000 + random.nextInt(900000)).toString()
                running = true
                setWant(ctx, true)
                lastError = ""
                resetCommandState()
                thread(name = "watch-mouse-http", isDaemon = true) { acceptLoop(ss) }
            } catch (e: Exception) {
                running = false
                try { server?.close() } catch (_: Exception) {}
                server = null
                return JSONObject().put("ok", false).put("running", false)
                    .put("error", "端口 $PORT 监听失败：${e.message}").toString()
            }
        }
        WatchFocusBridge.start(ctx)
        // 同时启动小米手环互联桥（小米手环 9 Pro 快应用通过 interconnect 发指令）
        try { WatchBandBridge.start(ctx) } catch (_: Throwable) {}
        return status()
    }

    /** 用户主动停止：关 HTTP 服务并移除光标，同时清掉「自动恢复」标记。 */
    fun stop() {
        stopInternal()
        appCtx?.let { setWant(it, false) }
    }

    private fun stopInternal() {
        running = false
        browserCode = ""
        svcRef = null
        resetCommandState()
        // 不在这里停 WatchBandBridge：手环快应用连的是 Lumo 的互联监听，即使「手表鼠标」开关没开，
        // 也要能收到手环消息并回一句明确提示（「请先在手机打开手表鼠标」），而不是让手环一直干等。
        WatchFocusBridge.allowMouse(false)
        try { server?.close() } catch (_: Exception) {}
        server = null
        if (Looper.myLooper() == Looper.getMainLooper()) {
            hideCursorOnMain()
        } else {
            main.post { hideCursorOnMain() }
        }
    }

    /** 无障碍服务断开/重建时调用：清场但不改「自动恢复」标记。 */
    fun shutdown() {
        stopInternal()
    }

    /**
     * 无障碍服务（重新）连接时调用：如果之前用户开着「手表鼠标」，
     * 恢复服务，不主动显示光标。Activity 回到前台也不会重置当前的显示状态。
     */
    fun onServiceReady(ctx: Context) {
        appCtx = ctx.applicationContext
        loadPrefs(ctx)
        val svc = PocketAccessibilityService.instance ?: return
        if (wantRunning(ctx) && (!running || svcRef !== svc)) {
            start(ctx)
        }
    }

    fun isRunning() = running

    /** 专注模式运行期间禁用悬浮窗：隐藏当前悬浮光标，并在专注结束前阻止它再次显示。 */
    fun suppressOverlayForFocus() {
        focusOverlaySuppressed = true
        main.removeCallbacks(dismissCursor)
        if (Looper.myLooper() == Looper.getMainLooper()) {
            hideCursorOnMain()
        } else {
            main.post { hideCursorOnMain() }
        }
    }

    /** 专注模式结束或关闭「专注时禁用悬浮窗」：恢复悬浮窗可用；手表鼠标仍开着则恢复显示光标。 */
    fun releaseOverlaySuppression() {
        if (!focusOverlaySuppressed) return
        focusOverlaySuppressed = false
        main.post {
            val svc = svcRef
            if (running && svc != null) showCursorOnMain(svc) else hideCursorOnMain()
        }
    }

    fun isOverlaySuppressed(): Boolean = focusOverlaySuppressed

    fun setVisible(show: Boolean): String {
        val svc = svcRef
        if (show && running && svc != null) showCursorOnMain(svc) else hideCursorOnMain()
        return status()
    }

    private fun setWant(ctx: Context, v: Boolean) {
        try {
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putBoolean("want_running", v).apply()
        } catch (_: Exception) {}
    }

    private fun wantRunning(ctx: Context): Boolean =
        try {
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getBoolean("want_running", false)
        } catch (_: Exception) { false }

    fun status(localUi: Boolean = true): String {
        val out = JSONObject()
        out.put("ok", true)
        out.put("running", running)
        out.put("accessibility", PocketAccessibilityService.instance != null)
        out.put("port", PORT)
        out.put("visible", visible)
        if (localUi && running) out.put("browserCode", browserCode)
        out.put("x", round1(cx))
        out.put("y", round1(cy))
        out.put("size_dp", round1(sizeDp))
        out.put("speed", round1(speed))
        if (lastError.isNotEmpty()) out.put("error", lastError)
        val arr = JSONArray()
        for (ip in hostIps()) arr.put(ip)
        out.put("ips", arr)
        if (running) { try { WatchFocusBridge.refresh() } catch (_: Throwable) {} }
        try {
            out.put("band", WatchBandBridge.statusJson())
            out.put("astro", WatchFocusBridge.diagnostics())
        } catch (_: Throwable) {}
        return out.toString()
    }

    /** 供手环互联桥（WatchBandBridge）调用：执行一条指令并返回 JSON 字符串。 */
    fun executeCommand(op: String, args: JSONObject): String {
        return try {
            handleOp(op, args)
        } catch (t: Throwable) {
            JSONObject().put("ok", false)
                .put("error", "执行失败：" + (t.message ?: t.javaClass.simpleName)).toString()
        }
    }

    /** 调整光标大小（dp）与移动灵敏度（倍率），落盘保存。 */
    fun config(ctx: Context, sizeDpArg: Double?, speedArg: Double?): String {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        var sizeChanged = false
        if (sizeDpArg != null) {
            val v = sizeDpArg.toFloat().coerceIn(20f, 72f)
            if (v != sizeDp) { sizeDp = v; sizeChanged = true }
        }
        if (speedArg != null) {
            speed = speedArg.toFloat().coerceIn(0.4f, 4.0f)
        }
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putFloat("size_dp", sizeDp).putFloat("speed", speed).apply()
        if (sizeChanged) {
            val svc = svcRef
            main.post {
                if (visible && svc != null) {
                    hideCursorOnMain()
                    showCursorOnMain(svc)
                }
            }
        }
        return status()
    }

    // ---------- HTTP 服务 ----------

    private fun acceptLoop(ss: ServerSocket) {
        while (running && server === ss && !ss.isClosed) {
            try {
                val s = ss.accept()
                if (!clients.tryAcquire()) { s.close(); continue }
                thread(isDaemon = true, name = "watch-http-client") {
                    try { handleClient(s, ss) } finally { clients.release() }
                }
            } catch (_: Exception) {
                if (!running || server !== ss || ss.isClosed) break
                try { Thread.sleep(60) } catch (_: InterruptedException) { break }
            }
        }
    }

    private fun handleClient(sock: Socket, listener: ServerSocket) {
        try {
            sock.soTimeout = 5000
            // Content-Length is measured in bytes, even when the payload contains Chinese.
            val reader = BufferedReader(InputStreamReader(sock.getInputStream(), Charsets.ISO_8859_1))
            val reqLine = reader.readLine() ?: return
            val parts = reqLine.split(" ")
            val fullPath = parts.getOrElse(1) { "/" }
            var contentLength = 0
            var code = ""
            var headerBytes = reqLine.length
            while (true) {
                val line = reader.readLine() ?: break
                if (line.isEmpty()) break
                headerBytes += line.length
                if (headerBytes > 16384) return
                val idx = line.indexOf(':')
                if (idx > 0) {
                    val k = line.substring(0, idx).trim().lowercase()
                    if (k == "x-lumo-code") code = line.substring(idx + 1).trim()
                    if (k == "content-length") {
                        contentLength = line.substring(idx + 1).trim().toIntOrNull() ?: 0
                    }
                }
            }
            var body = ""
            if (contentLength > 0) {
                val buf = CharArray(contentLength.coerceAtMost(65536))
                var read = 0
                val want = contentLength.coerceAtMost(buf.size)
                while (read < want) {
                    val n = reader.read(buf, read, want - read)
                    if (n <= 0) break
                    read += n
                }
                body = String(String(buf, 0, read).toByteArray(Charsets.ISO_8859_1), Charsets.UTF_8)
            }
            val path = fullPath.substringBefore('?')
            if (server !== listener || !running) return
            val allowed = code.isNotEmpty() && code == browserCode
            val status: String
            val ctype: String
            val resp: String
            when (path) {
                "/", "/index", "/index.html" -> {
                    status = "200 OK"; ctype = "text/html; charset=utf-8"; resp = HTML
                }
                "/status" -> {
                    ctype = "application/json; charset=utf-8"
                    if (allowed || sock.inetAddress.isLoopbackAddress) {
                        status = "200 OK"; resp = status(false)
                    } else {
                        status = "403 Forbidden"; resp = """{"ok":false,"error":"请先配对"}"""
                    }
                }
                "/cmd" -> {
                    val args = JSONObject()
                    if (body.isNotBlank()) {
                        try {
                            val parsed = JSONObject(body)
                            val keys = parsed.keys()
                            while (keys.hasNext()) {
                                val k = keys.next()
                                args.put(k, parsed.get(k))
                            }
                        } catch (_: Exception) {}
                    }
                    val op = args.optString("op", args.optString("cmd", ""))
                    ctype = "application/json; charset=utf-8"
                    if (!allowed || parts.first() != "POST") {
                        if (code.isNotEmpty()) Thread.sleep(450)
                        status = "403 Forbidden"
                        resp = """{"ok":false,"pair":true,"error":"请输入本次配对码"}"""
                    } else {
                        status = "200 OK"
                        resp = executeCommand(op, args)
                    }
                }
                "/favicon.ico" -> { status = "204 No Content"; ctype = "text/plain"; resp = "" }
                else -> { status = "404 Not Found"; ctype = "text/plain; charset=utf-8"; resp = "not found" }
            }
            val bytes = resp.toByteArray(Charsets.UTF_8)
            val out = sock.getOutputStream()
            val header = "HTTP/1.1 " + status + "\r\n" +
                "Content-Type: " + ctype + "\r\n" +
                "Content-Length: " + bytes.size + "\r\n" +
                "Cache-Control: no-store\r\n" +
                "Connection: close\r\n\r\n"
            out.write(header.toByteArray(Charsets.US_ASCII))
            if (bytes.isNotEmpty()) out.write(bytes)
            out.flush()
        } catch (_: Exception) {
            // 单次请求失败不影响服务
        } finally {
            try { sock.close() } catch (_: Exception) {}
        }
    }

    // ---------- 指令分发 ----------

    private fun handleOp(op: String, args: JSONObject): String {
        val o = op.trim().lowercase()
        val svc = svcRef
        val id: Any? = if (args.has("id")) args.opt("id") else null
        fun reply(ok: Boolean, extra: JSONObject.() -> Unit = {}): String {
            val j = JSONObject().put("ok", ok).put("op", o)
            if (id != null) j.put("id", id)
            j.extra()
            return j.toString()
        }
        fun reject(expired: Boolean, message: String): String = reply(false) {
            if (expired) put("expired", true)
            put("error", message)
        }
        if (o == "ping") return reply(true) { put("pong", true) }
        if (o == "status") return status(false)
        if (!running || svc == null) return reject(false, "手机端「手表鼠标」未开启：请在 Lumo → 设置 → 手表鼠标 打开开关")

        // 1) 过期指令拦截：在插件队列里停留过久、或客户端时间戳超过有效期的一律不执行
        val ttl = args.optLong("ttl_ms", 0L).let { if (it in 100L..30_000L) it else DEFAULT_TTL_MS }
        val queueAge = args.optLong("age_ms", 0L)
        if (queueAge > ttl) return reject(true, "指令已过期（排队 ${queueAge}ms）")
        val ts = args.optLong("ts", 0L)
        if (ts > 0L) {
            val age = System.currentTimeMillis() - ts
            if (age > ttl) return reject(true, "指令已过期（${age}ms）")
            if (age < -30_000L) return reject(true, "指令时间戳异常")
        }
        // 2) 序号去重：同一客户端会话(sid)只接受严格递增的序号，重复/乱序回放的旧指令直接拦截
        val seq = args.optLong("seq", -1L)
        if (seq >= 0L) {
            val sid = args.optString("sid", "default").take(48)
            if (lastSeqBySession.size > 24 && !lastSeqBySession.containsKey(sid)) {
                lastSeqBySession.clear() // 防止长期运行时无限累积旧会话
            }
            val holder = lastSeqBySession.computeIfAbsent(sid) {
                java.util.concurrent.atomic.AtomicLong(-1L)
            }
            while (true) {
                val prev = holder.get()
                if (seq <= prev) return reject(true, "重复或过期指令（seq=$seq）")
                if (holder.compareAndSet(prev, seq)) break
            }
        }

        val current = svc!!
        val epoch = touchEpoch.get()
        fun runTouch(timeoutMs: Long, gesture: (AccessibilityService) -> Boolean, failMsg: String): String {
            var ok = false
            var skipped = false
            val ran = runOnMain(timeoutMs) {
                if (!running || svcRef !== current || touchEpoch.get() != epoch) {
                    skipped = true
                } else {
                    ok = gesture(current)
                }
            }
            if (!ran) return reply(false) { put("timeout", true); put("error", "执行超时，系统未响应，请重试") }
            if (skipped) return reject(true, "指令已取消")
            if (!ok) return reply(false) { put("error", lastError.ifBlank { failMsg }) }
            return reply(true) {}
        }

        return when (o) {
            "move" -> {
                val dx = args.optDouble("dx", 0.0).toFloat()
                val dy = args.optDouble("dy", 0.0).toFloat()
                if (!dx.isFinite() || !dy.isFinite()) return reject(false, "位移参数无效")
                val ran = runOnMain(300L) {
                    if (running && svcRef === current && touchEpoch.get() == epoch) doMove(current, dx, dy)
                }
                if (!ran) return reply(false) { put("timeout", true); put("error", "执行超时，系统未响应，请重试") }
                reply(true) { put("x", round1(cx)); put("y", round1(cy)); put("visible", visible) }
            }
            "click", "tap" -> runTouch(MAIN_EXEC_TIMEOUT_MS, { doTap(it, 60L) }, "点击下发失败")
            "longpress", "press" -> runTouch(MAIN_EXEC_TIMEOUT_MS, { doTap(it, 700L) }, "长按下发失败")
            "dblclick", "double" -> {
                val first = runTouch(MAIN_EXEC_TIMEOUT_MS, { doTap(it, 50L) }, "双击下发失败")
                if (!JSONObject(first).optBoolean("ok")) return first
                // 第二下 110ms 后发出，若期间收到「取消触控」会被撤销
                scheduleTouch(110L) { if (running && svcRef === current) doTap(current, 50L) }
                first
            }
            "scroll" -> {
                val dy = args.optDouble("dy", 0.0).toFloat()
                if (!dy.isFinite()) return reject(false, "滚动参数无效")
                runTouch(MAIN_EXEC_TIMEOUT_MS, { doScroll(it, dy) }, "滑动下发失败")
            }
            "back", "home", "recents", "recent" -> {
                val action = when (o) {
                    "back" -> AccessibilityService.GLOBAL_ACTION_BACK
                    "home" -> AccessibilityService.GLOBAL_ACTION_HOME
                    else -> AccessibilityService.GLOBAL_ACTION_RECENTS
                }
                var ok = false
                val ran = runOnMain(MAIN_EXEC_TIMEOUT_MS) {
                    if (running && svcRef === current) ok = current.performGlobalAction(action)
                }
                if (!ran) return reply(false) { put("timeout", true); put("error", "执行超时，系统未响应，请重试") }
                if (!ok) return reply(false) { put("error", "系统未执行该导航动作") }
                reply(true) {}
            }
            "show" -> {
                val ran = runOnMain(MAIN_EXEC_TIMEOUT_MS) {
                    if (running && svcRef === current) showCursorOnMain(current)
                }
                if (!ran) return reply(false) { put("timeout", true); put("error", "执行超时，系统未响应，请重试") }
                if (!visible) return reply(false) {
                    put("visible", false)
                    put("error", lastError.ifBlank { "光标显示失败" })
                }
                reply(true) { put("visible", true); put("x", round1(cx)); put("y", round1(cy)) }
            }
            "hide" -> {
                val ran = runOnMain(MAIN_EXEC_TIMEOUT_MS) { hideCursorOnMain() }
                if (!ran) return reply(false) { put("timeout", true); put("error", "执行超时，系统未响应，请重试") }
                reply(true) { put("visible", false) }
            }
            "cancel" -> {
                val n = cancelPendingTouches()
                reply(true) { put("cancelled", n); put("visible", visible) }
            }
            else -> reject(false, "未知指令：$op")
        }
    }

    // ---------- 光标与手势 ----------

    private fun doMove(svc: AccessibilityService, dx: Float, dy: Float) {
        if (!running || svc !== svcRef || !dx.isFinite() || !dy.isFinite() || (dx == 0f && dy == 0f)) return
        if (!visible) showCursorOnMain(svc)
        refreshCursorTimeout()
        val dm = svc.resources.displayMetrics
        val w = dm.widthPixels.toFloat()
        val h = dm.heightPixels.toFloat()
        val half = cursorSizePx.coerceAtLeast(1) / 2f
        cx = (cx + dx * speed).coerceIn(half, (w - half).coerceAtLeast(half))
        cy = (cy + dy * speed).coerceIn(half, (h - half).coerceAtLeast(half))
        updateCursorPos()
    }

    private fun doTap(svc: AccessibilityService, duration: Long): Boolean {
        if (!running || svc !== svcRef) return false
        if (!visible) showCursorOnMain(svc)
        if (!visible) return false
        refreshCursorTimeout()
        return try {
            val path = Path().apply { moveTo(cx, cy) }
            val stroke = GestureDescription.StrokeDescription(path, 0, duration)
            val ok = svc.dispatchGesture(
                GestureDescription.Builder().addStroke(stroke).build(), null, null
            )
            if (!ok) lastError = "系统拒绝手势（可能上一次手势尚未结束）"
            ok
        } catch (e: Exception) {
            lastError = "手势下发失败：" + (e.message ?: "")
            false
        }
    }

    private fun doScroll(svc: AccessibilityService, dy: Float): Boolean {
        if (!running || svc !== svcRef || !dy.isFinite() || kotlin.math.abs(dy) < 6f) return false
        if (!visible) showCursorOnMain(svc)
        if (!visible) return false
        refreshCursorTimeout()
        val dm = svc.resources.displayMetrics
        val h = dm.heightPixels.toFloat()
        val half = dy / 2f
        val y1 = (cy - half).coerceIn(2f, h - 2f)
        val y2 = (cy + half).coerceIn(2f, h - 2f)
        if (kotlin.math.abs(y2 - y1) < 6f) return false
        return try {
            val path = Path().apply {
                moveTo(cx, y1)
                lineTo(cx, y2)
            }
            val stroke = GestureDescription.StrokeDescription(path, 0, 240)
            val ok = svc.dispatchGesture(
                GestureDescription.Builder().addStroke(stroke).build(), null, null
            )
            if (!ok) lastError = "系统拒绝滑动手势（可能上一次手势尚未结束）"
            ok
        } catch (e: Exception) {
            lastError = "滑动下发失败：" + (e.message ?: "")
            false
        }
    }

    private fun showCursorOnMain(svc: AccessibilityService) {
        if (!running || svc !== svcRef) return
        if (focusOverlaySuppressed) return
        try {
            if (cursorView == null) {
                cursorSizePx = dp(svc, sizeDp)
                val v = CursorView(svc)
                val wm = svc.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                val type = if (Build.VERSION.SDK_INT >= 22) {
                    WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
                } else {
                    @Suppress("DEPRECATION")
                    WindowManager.LayoutParams.TYPE_PHONE
                }
                val p = WindowManager.LayoutParams(
                    cursorSizePx,
                    cursorSizePx,
                    type,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                        WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
                    PixelFormat.TRANSLUCENT
                )
                p.gravity = Gravity.TOP or Gravity.START
                wm.addView(v, p)
                cursorView = v
                cursorWm = wm
                lp = p
            }
            val dm = svc.resources.displayMetrics
            if (cx <= 0f || cy <= 0f) {
                cx = dm.widthPixels / 2f
                cy = dm.heightPixels / 2f
            }
            val half = cursorSizePx / 2f
            cx = cx.coerceIn(half, (dm.widthPixels - half).coerceAtLeast(half))
            cy = cy.coerceIn(half, (dm.heightPixels - half).coerceAtLeast(half))
            visible = true
            refreshCursorTimeout()
            updateCursorPos()
            lastError = ""
        } catch (e: Exception) {
            lastError = "光标悬浮窗添加失败：" + (e.message ?: "")
        }
    }

    private fun hideCursorOnMain() {
        main.removeCallbacks(dismissCursor)
        val v = cursorView
        val wm = cursorWm
        try {
            if (v != null && wm != null) wm.removeView(v)
        } catch (_: Exception) {}
        cursorView = null
        cursorWm = null
        lp = null
        visible = false
    }

    private fun updateCursorPos() {
        val p = lp ?: return
        val v = cursorView ?: return
        val wm = cursorWm ?: return
        p.x = (cx - cursorSizePx / 2f).toInt()
        p.y = (cy - cursorSizePx / 2f).toInt()
        try { wm.updateViewLayout(v, p) } catch (_: Exception) {}
    }

    // ---------- 工具 ----------

    private fun dp(ctx: Context, v: Float): Int =
        (v * ctx.resources.displayMetrics.density).toInt().coerceAtLeast(8)

    private fun round1(v: Float): Double = (Math.round(v * 10.0) / 10.0)

    private fun loadPrefs(ctx: Context) {
        val sp = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        sizeDp = sp.getFloat("size_dp", 36f).coerceIn(20f, 72f)
        speed = sp.getFloat("speed", 1.5f).coerceIn(0.4f, 4.0f)
    }

    private fun hostIps(): List<String> {
        val out = ArrayList<String>()
        try {
            val ifaces = NetworkInterface.getNetworkInterfaces() ?: return out
            for (nif in ifaces) {
                if (!nif.isUp || nif.isLoopback || nif.isPointToPoint || nif.name.startsWith("tun")) continue
                for (addr in nif.inetAddresses) {
                    if (addr is Inet4Address && !addr.isLoopbackAddress && addr.isSiteLocalAddress) {
                        val host = addr.hostAddress ?: continue
                        if (!out.contains(host)) out.add(host)
                    }
                }
            }
        } catch (_: Exception) {}
        return out
    }

    /** 光标样式：紫色圆点 + 白色描边 + 半透明光晕，和 App 主题色一致。 */
    private class CursorView(ctx: Context) : View(ctx) {
        private val halo = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0x556C5CE7
            style = Paint.Style.FILL
        }
        private val core = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF6C5CE7.toInt()
            style = Paint.Style.FILL
        }
        private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.STROKE
        }
        private val pin = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.FILL
        }

        override fun onDraw(canvas: Canvas) {
            val w = width.toFloat()
            val h = height.toFloat()
            val r = w.coerceAtMost(h) / 2f
            ring.strokeWidth = (r * 0.10f).coerceAtLeast(2f)
            canvas.drawCircle(w / 2f, h / 2f, r * 0.98f, halo)
            canvas.drawCircle(w / 2f, h / 2f, r * 0.70f, core)
            canvas.drawCircle(w / 2f, h / 2f, r * 0.70f, ring)
            canvas.drawCircle(w / 2f, h / 2f, r * 0.22f, pin)
        }
    }

    // ---------- 手表浏览器打开的触控板网页 ----------

    private val HTML = """
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<meta name="mobile-web-app-capable" content="yes">
<title>腕上鼠标 · Lumo</title>
<style>
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent;user-select:none;-webkit-user-select:none}
html,body{margin:0;height:100%;background:#0f0f14;color:#eceaf6;font-family:-apple-system,"PingFang SC","HarmonyOS Sans SC",sans-serif;overflow:hidden}
body{display:flex;flex-direction:column;padding:6px 6px 8px}
header{display:flex;align-items:center;gap:6px;font-size:12px;color:#a9a6c0;padding:2px 4px 6px}
header b{color:#eceaf6;font-weight:600}
#st{margin-left:auto;font-size:11px;color:#7ee0a8}
#pad{flex:1;min-height:110px;border-radius:18px;background:radial-gradient(circle at 50% 40%,#24213a,#15131f);border:1px solid #2c2942;display:flex;align-items:center;justify-content:center;touch-action:none}
#hint{font-size:11px;color:#6f6c86;text-align:center;line-height:1.7;padding:0 12px;pointer-events:none}
.row{display:flex;gap:6px;margin-top:6px}
button{flex:1;min-height:52px;border:0;border-radius:14px;background:#232134;color:#eceaf6;font-size:15px;font-weight:600;font-family:inherit;padding:0 2px}
button:active{background:#3a3658}
button.primary{background:#6C5CE7;color:#fff}
button.primary:active{background:#5a4bd0}
button.small{font-size:13px}
</style>
</head>
<body>
<header><b>Lumo</b> 腕上鼠标<span id="st">待配对</span></header>
<form id="pair" style="display:flex;gap:6px;margin-bottom:6px">
  <input id="code" type="password" inputmode="numeric" autocomplete="off" maxlength="6" required placeholder="手机上的 6 位配对码" style="width:65%;min-width:0;border:0;border-radius:12px;padding:8px">
  <button class="primary" type="submit">配对</button>
</form>
<div id="pad"><div id="hint">在触控区滑动 → 移动手机光标<br>轻点 = 左键 · 按住不动 = 长按</div></div>
<div class="row"><button id="bBack">返回</button><button id="bHome">主页</button><button id="bRec">最近</button></div>
<div class="row"><button id="bClick" class="primary">左键</button><button id="bLong">长按</button><button id="bUp">▲上滑</button><button id="bDown">▼下滑</button></div>
<div class="row"><button id="bDbl" class="small">双击</button><button id="bShow" class="small">显示光标</button><button id="bHide" class="small">隐藏光标</button></div>
<script>
(function(){
  var pad=document.getElementById('pad'), st=document.getElementById('st');
  var pair=document.getElementById('pair'), input=document.getElementById('code'), key='';
  var sid=String(Date.now())+'-'+String(Math.floor(Math.random()*1e6));
  var seq=0;
  pair.addEventListener('submit',function(e){
    e.preventDefault();
    if(input.value.length!==6){st.textContent='请输入 6 位数字';return;}
    key=input.value;input.value='';send('ping');
  });
  function post(body, keepalive){
    var ctl=(typeof AbortController!=='undefined') ? new AbortController() : null;
    var timer=ctl ? setTimeout(function(){ if(ctl){try{ctl.abort();}catch(e){}} }, 2500) : 0;
    var opt={method:'POST',headers:{'Content-Type':'application/json','X-Lumo-Code':key},body:JSON.stringify(body),keepalive:!!keepalive};
    if(ctl){opt.signal=ctl.signal;}
    return fetch('/cmd',opt).then(function(r){ if(timer){clearTimeout(timer);} return r.json(); })
      .then(function(j){ if(timer){clearTimeout(timer);} return j; },
            function(){ if(timer){clearTimeout(timer);} return {ok:false,timeout:true,error:'回执超时'}; });
  }
  function send(op, extra){
    if(!key){st.textContent='请先配对';return;}
    var body={op:op};
    if(op!=='ping' && op!=='status'){ body.sid=sid; body.seq=++seq; }
    if(extra){for(var k in extra){body[k]=extra[k];}}
    return post(body,false).then(function(j){
        if(j.pair){key='';pair.style.display='flex';}
        if(j.pong){pair.style.display='none';}
        if(j.ok){ st.textContent='已连接'; }
        else if(j.timeout || j.expired){ st.textContent=j.error||'回执超时'; }
        else { st.textContent=j.error||'操作失败'; }
        return j;
      });
  }
  function sendCancel(){
    if(!key){return;}
    try{ post({op:'cancel',sid:sid,seq:++seq},true); }catch(e){}
  }
  function buzz(ms){ if(navigator.vibrate){ try{navigator.vibrate(ms);}catch(e){} } }
  var drag=null, moved=false, longFired=false, lpTimer=null, pendX=0, pendY=0, raf=0;
  function flush(){
    raf=0;
    if(Math.abs(pendX)<0.01 && Math.abs(pendY)<0.01){return;}
    var dx=Math.round(pendX*10)/10, dy=Math.round(pendY*10)/10;
    pendX=0; pendY=0;
    send('move',{dx:dx,dy:dy});
  }
  function queueMove(dx,dy){
    pendX+=dx; pendY+=dy;
    if(!raf){ raf=requestAnimationFrame(flush); }
  }
  pad.addEventListener('pointerdown',function(e){
    if(drag || !key || pair.style.display!=='none'){return;}
    drag={id:e.pointerId,x:e.clientX,y:e.clientY};
    moved=false; longFired=false;
    try{ pad.setPointerCapture(e.pointerId); }catch(err){}
    clearTimeout(lpTimer);
    lpTimer=setTimeout(function(){
      if(drag && !moved && !longFired){ longFired=true; send('longpress'); buzz(30); }
    },650);
    e.preventDefault();
  },{passive:false});
  pad.addEventListener('pointermove',function(e){
    if(!drag || e.pointerId!==drag.id){return;}
    var dx=e.clientX-drag.x, dy=e.clientY-drag.y;
    drag.x=e.clientX; drag.y=e.clientY;
    if(Math.abs(dx)+Math.abs(dy)>0.5){
      if(!moved){ moved=true; clearTimeout(lpTimer); }
      queueMove(dx,dy);
    }
    e.preventDefault();
  },{passive:false});
  function endPointer(e){
    if(!drag || (e && e.pointerId!==drag.id)){return;}
    clearTimeout(lpTimer);
    if(!moved && !longFired){ send('click'); buzz(12); }
    drag=null;
  }
  pad.addEventListener('pointerup',endPointer);
  function cancelPointer(){
    clearTimeout(lpTimer); if(raf){cancelAnimationFrame(raf);}
    raf=0;pendX=0;pendY=0;
    var hadDrag=drag!==null;
    drag=null;
    if(hadDrag){ sendCancel(); }
  }
  pad.addEventListener('pointercancel',cancelPointer);
  window.addEventListener('blur',cancelPointer);
  document.addEventListener('visibilitychange',function(){ if(document.hidden){ cancelPointer(); } });
  pad.addEventListener('contextmenu',function(e){e.preventDefault();});
  function bind(id,op){document.getElementById(id).addEventListener('click',function(){ send(op); buzz(10); });}
  bind('bClick','click'); bind('bLong','longpress'); bind('bBack','back'); bind('bHome','home');
  bind('bRec','recents'); bind('bShow','show'); bind('bHide','hide'); bind('bDbl','dblclick');
  document.getElementById('bUp').addEventListener('click',function(){ send('scroll',{dy:-360}); buzz(10); });
  document.getElementById('bDown').addEventListener('click',function(){ send('scroll',{dy:360}); buzz(10); });
  setInterval(function(){ if(key && !document.hidden) send('ping'); }, 8000);
})();
</script>
</body>
</html>
""".trimIndent()
}
