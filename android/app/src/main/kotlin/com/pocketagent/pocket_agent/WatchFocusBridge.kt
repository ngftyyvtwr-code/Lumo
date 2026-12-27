package com.pocketagent.pocket_agent

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

/** Bridges watch commands through the already connected AstroBox plugin. */
object WatchFocusBridge {
    private const val BASE_URL = "http://127.0.0.1:42873"
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private var busy = false
    private var wakeRequested = false
    private var failures = 0
    private var lastSync = 0L
    private var lastState = ""
    private var lastCheck = 0L
    @Volatile private var supportsExchange = false
    @Volatile private var mouseAllowed = false
    @Volatile private var mouseSession = 0L
    @Volatile private var mouseUntil = 0L

    fun allowMouse(enabled: Boolean) {
        mouseSession++
        mouseAllowed = enabled && WatchMouse.isRunning() && readyForDelivery() &&
            registered && supportsExchange && seenWatch
        mouseUntil = if (mouseAllowed) android.os.SystemClock.elapsedRealtime() + 60_000L else 0L
        refresh()
    }

    private fun mouseEnabled(): Boolean =
        mouseAllowed && WatchMouse.isRunning() && readyForDelivery() && registered && seenWatch &&
            android.os.SystemClock.elapsedRealtime() < mouseUntil
    @Volatile private var deviceCount = 0
    @Volatile private var registered = false
    @Volatile private var checkedAt = 0L
    @Volatile private var seenWatch = false

    /** 超过这个时长没有拿到插件真实的设备列表，就不再声称「已连接」。 */
    private const val REACHABLE_WINDOW_MS = 6_000L
    private const val FOCUS_COMMAND_MAX_AGE_MS = 4_000L
    private val MOUSE_OPS = setOf(
        "move", "tap", "click", "longpress", "dblclick", "scroll", "show", "hide",
        "home", "back", "recents", "cancel"
    )
    private val FOCUS_OPS = setOf(
        "focus_pause", "focus_resume", "focus_status", "pause", "resume",
        "focus_start", "focus_stop", "focus_on", "focus_off", "start_focus", "stop_focus"
    )
    @Volatile private var appCtx: Context? = null

    private fun reachable(): Boolean = checkedAt != 0L &&
        android.os.SystemClock.elapsedRealtime() - checkedAt < REACHABLE_WINDOW_MS

    fun readyForDelivery(): Boolean = deviceCount == 1 && reachable()

    fun diagnostics(): JSONObject = JSONObject()
        .put("reachable", reachable())
        .put("multiple", reachable() && deviceCount > 1)
        .put("connected", readyForDelivery())
        .put("interconnect", readyForDelivery() && registered)
        .put("watch_active", readyForDelivery() && seenWatch)
        .put("exchange", supportsExchange)
        .put("mouse_enabled", mouseEnabled())
        .put("focus", FocusCaptureService.isRunning)
        .put("paused", FocusCaptureService.isPaused)

    private val poll = object : Runnable {
        override fun run() {
            if (busy) { wakeRequested = true; return }
            busy = true
            io.execute {
                val delay = try {
                    pollOnce().also { failures = 0 }
                } catch (_: Exception) {
                    mouseAllowed = false
                    deviceCount = 0
                    checkedAt = 0L
                    lastSync = 0L
                    lastCheck = 0L
                    failures = (failures + 1).coerceAtMost(4)
                    (1000L shl failures).coerceAtMost(if (FocusCaptureService.isRunning) 8000L else 16000L)
                }
                main.post {
                    busy = false
                    FocusCaptureService.connectionChanged()
                    main.removeCallbacks(this)
                    if (wakeRequested) {
                        wakeRequested = false
                        main.post(this)
                    } else {
                        // 保持低频轮询：专注模式空闲时也要接收手环发起的「开启/关闭专注模式」指令
                        main.postDelayed(this, delay)
                    }
                }
            }
        }
    }

    fun start(context: Context) {
        appCtx = context.applicationContext
        refresh()
    }

    fun refresh() {
        main.post {
            main.removeCallbacks(poll)
            main.post(poll)
        }
    }

    private fun health(reply: JSONObject, now: Long) {
        deviceCount = reply.optJSONArray("devices")?.length() ?: 0
        registered = reply.optBoolean("interconnect", false)
        supportsExchange = reply.optBoolean("exchange", false)
        seenWatch = reply.optBoolean("watch_active", false)
        if (!registered || deviceCount != 1 || !seenWatch) mouseAllowed = false
        checkedAt = now
        lastCheck = now
    }

    // Older bridges need two requests. New bridges return state and commands in one round trip.
    private fun pollOnce(): Long {
        val now = android.os.SystemClock.elapsedRealtime()
        val running = FocusCaptureService.isRunning
        val paused = running && FocusCaptureService.isPaused
        val session = mouseSession
        val mouse = mouseEnabled()
        val key = "$running:$paused:$mouse"
        if (!supportsExchange && (lastCheck == 0L || now - lastCheck >= 6_000L || key != lastState)) {
            health(request("GET", "/health"), now)
        }
        var response: JSONObject? = null
        if (supportsExchange || key != lastState || lastSync == 0L || now - lastSync >= 10_000L) {
            val state = JSONObject().put("running", running).put("paused", paused)
                .put("mouse", mouse).put("exchange", true)
            val reply = request("POST", "/focus/state", state.toString())
            if (reply.has("commands") && reply.has("devices")) {
                response = reply
                health(reply, now)
            } else supportsExchange = false
            lastState = key
            lastSync = now
        }
        if (response == null && running && readyForDelivery()) {
            response = request("GET", "/watch/commands")
        }
        val commands = response?.optJSONArray("commands")
        for (i in 0 until (commands?.length() ?: 0)) {
            val item = commands?.optJSONObject(i) ?: continue
            val addr = item.optString("addr")
            val payload = item.optString("payload")
            if (addr.isBlank() || payload.isBlank()) continue
            val args = try { JSONObject(payload) } catch (_: Exception) { continue }
            val op = args.optString("op", args.optString("cmd")).lowercase()
            if (!readyForDelivery()) continue
            val ageMs = item.optLong("age_ms", 0L).coerceAtLeast(0L)
            try {
                val reply = when (op) {
                    in FOCUS_OPS -> {
                        if (ageMs > FOCUS_COMMAND_MAX_AGE_MS) {
                            expiredReply(op, args, "指令已过期")
                        } else {
                            FocusCaptureService.handleWatchCommand(payload, appCtx)
                        }
                    }
                    in MOUSE_OPS -> {
                        if (!mouse || !mouseEnabled() || mouseSession != session ||
                            !item.optBoolean("paired") || !supportsExchange) continue
                        mouseUntil = android.os.SystemClock.elapsedRealtime() + 60_000L
                        // 把在插件队列里等待的时长交给 WatchMouse，由它按 TTL 拦截过期指令
                        args.put("age_ms", ageMs)
                        val result = WatchMouse.executeCommand(op, args)
                        if (op == "move" && JSONObject(result).optBoolean("ok")) continue
                        result
                    }
                    else -> continue
                }
                replySafe(addr, reply)
            } catch (t: Throwable) {
                if (op != "move") {
                    replySafe(addr, JSONObject().put("ok", false).put("op", op)
                        .put("error", "执行失败：" + (t.message ?: t.javaClass.simpleName)).toString())
                }
            }
        }
        return when {
            !readyForDelivery() -> if (running) 4_000L else 8_000L
            mouseEnabled() -> 90L
            running && (registered || !supportsExchange) -> 500L
            else -> 2_000L
        }
    }

    private fun expiredReply(op: String, args: JSONObject, message: String): String {
        val out = JSONObject().put("ok", false).put("op", op)
            .put("expired", true).put("error", message)
        if (args.has("id")) out.put("id", args.opt("id"))
        return out.toString()
    }

    /** 回执发送失败（例如手环恰好断开）只影响这一条，不能拖垮后续轮询或把失败当成功。 */
    private fun replySafe(addr: String, payload: String) {
        try {
            val body = JSONObject().put("addr", addr).put("payload", payload)
            request("POST", "/watch/reply", body.toString())
        } catch (_: Throwable) {
            // 手环会按回执超时处理并重新查询状态
        }
    }

    private fun request(method: String, path: String, body: String? = null): JSONObject {
        val conn = URL(BASE_URL + path).openConnection(java.net.Proxy.NO_PROXY) as HttpURLConnection
        try {
            conn.requestMethod = method
            conn.connectTimeout = 800
            conn.readTimeout = 2500
            conn.instanceFollowRedirects = false
            conn.setRequestProperty("Accept", "application/json")
            if (body != null) {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            }
            check(conn.responseCode in 200..299)
            return JSONObject(conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() })
                .also { check(it.optBoolean("ok", true)) }
        } finally {
            conn.disconnect()
        }
    }
}
