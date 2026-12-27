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
import java.net.URLDecoder
import kotlin.concurrent.thread

/**
 * 手表鼠标（腕上触控板）：把手机变成「被手表遥控的鼠标」。
 *
 * 手机端在屏幕上画一个无障碍悬浮光标（不需要悬浮窗权限，跟着无障碍服务走），
 * 并开一个局域网 HTTP 服务：
 *   GET  /        手表浏览器打开的触控板网页（滑动=移动光标，轻点=左键，长按=长按）
 *   GET  /status  当前状态（端口、光标坐标、本机 IP、灵敏度…）
 *   POST /cmd     JSON 指令：{op: move|click|longpress|dblclick|scroll|back|home|recents|show|hide, dx, dy}
 *   GET  /cmd?op=click&dx=10   也支持，方便 adb / 浏览器地址栏直接调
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

    private var cursorView: View? = null
    private var cursorWm: WindowManager? = null
    private var lp: WindowManager.LayoutParams? = null
    private var cursorSizePx = 0

    private var sizeDp = 36f
    private var speed = 1.5f
    private var lastError = ""

    // ---------- 对外（MethodChannel / HTTP）入口 ----------

    /** 启动：开 HTTP 服务并显示光标。返回 status JSON 字符串。 */
    fun start(ctx: Context): String {
        appCtx = ctx.applicationContext
        val svc = PocketAccessibilityService.instance
        if (svc == null) {
            return JSONObject().put("ok", false).put("running", false)
                .put("error", "无障碍服务未连接：请到 系统设置 → 无障碍 开启「随身智能体」").toString()
        }
        svcRef = svc
        loadPrefs(ctx)
        setWant(ctx, true)
        if (!running) {
            try {
                val ss = ServerSocket()
                ss.reuseAddress = true
                ss.bind(InetSocketAddress(PORT))
                server = ss
                running = true
                lastError = ""
                thread(name = "watch-mouse-http", isDaemon = true) { acceptLoop(ss) }
            } catch (e: Exception) {
                running = false
                try { server?.close() } catch (_: Exception) {}
                server = null
                return JSONObject().put("ok", false).put("running", false)
                    .put("error", "端口 $PORT 监听失败：${e.message}").toString()
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            showCursorOnMain(svc)
        } else {
            val latch = java.util.concurrent.CountDownLatch(1)
            main.post {
                showCursorOnMain(svc)
                latch.countDown()
            }
            try { latch.await(2, java.util.concurrent.TimeUnit.SECONDS) } catch (_: Exception) {}
        }
        // 同时启动小米手环互联桥（小米手环 9 Pro 快应用通过 interconnect 发指令）
        try { WatchBandBridge.start(ctx) } catch (_: Throwable) {}
        return status()
    }

    /** 用户主动停止：关 HTTP 服务并移除光标，同时清掉「自动恢复」标记。 */
    fun stop() {
        stopInternal()
        appCtx?.let { setWant(it, false) }
        try { WatchBandBridge.stop() } catch (_: Throwable) {}
    }

    private fun stopInternal() {
        running = false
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
        svcRef = null
    }

    /**
     * 无障碍服务（重新）连接时调用：如果之前用户开着「手表鼠标」，
     * 系统重建无障碍绑定（荣耀会周期性重绑 / 应用被拉起）后自动恢复服务与光标。
     */
    fun onServiceReady(ctx: Context) {
        appCtx = ctx.applicationContext
        loadPrefs(ctx)
        if (wantRunning(ctx) && PocketAccessibilityService.instance != null) {
            if (!running) {
                start(ctx)
            } else {
                showCursorOnMain(PocketAccessibilityService.instance!!)
                try { WatchBandBridge.start(ctx) } catch (_: Throwable) {}
            }
        }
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

    fun status(): String {
        val out = JSONObject()
        out.put("ok", true)
        out.put("running", running)
        out.put("accessibility", PocketAccessibilityService.instance != null)
        out.put("port", PORT)
        out.put("visible", visible)
        out.put("x", round1(cx))
        out.put("y", round1(cy))
        out.put("size_dp", round1(sizeDp))
        out.put("speed", round1(speed))
        if (lastError.isNotEmpty()) out.put("error", lastError)
        val arr = JSONArray()
        for (ip in hostIps()) arr.put(ip)
        out.put("ips", arr)
        try {
            out.put("band", WatchBandBridge.statusJson())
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
        while (running) {
            try {
                val s = ss.accept()
                thread(isDaemon = true) { handleClient(s) }
            } catch (_: Exception) {
                if (!running) break
                try { Thread.sleep(60) } catch (_: InterruptedException) { break }
            }
        }
    }

    private fun handleClient(sock: Socket) {
        try {
            sock.soTimeout = 5000
            val reader = BufferedReader(InputStreamReader(sock.getInputStream(), Charsets.UTF_8))
            val reqLine = reader.readLine() ?: return
            val parts = reqLine.split(" ")
            val fullPath = parts.getOrElse(1) { "/" }
            var contentLength = 0
            while (true) {
                val line = reader.readLine() ?: break
                if (line.isEmpty()) break
                val idx = line.indexOf(':')
                if (idx > 0) {
                    val k = line.substring(0, idx).trim().lowercase()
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
                body = String(buf, 0, read)
            }
            val path = fullPath.substringBefore('?')
            val query = fullPath.substringAfter('?', "")
            val status: String
            val ctype: String
            val resp: String
            when (path) {
                "/", "/index", "/index.html" -> {
                    status = "200 OK"; ctype = "text/html; charset=utf-8"; resp = HTML
                }
                "/status" -> {
                    status = "200 OK"; ctype = "application/json; charset=utf-8"; resp = status()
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
                    for (kv in query.split('&')) {
                        if (kv.isEmpty()) continue
                        val i = kv.indexOf('=')
                        if (i <= 0) continue
                        val k = URLDecoder.decode(kv.substring(0, i), "UTF-8")
                        val v = URLDecoder.decode(kv.substring(i + 1), "UTF-8")
                        args.put(k, v)
                    }
                    val op = args.optString("op", args.optString("cmd", ""))
                    status = "200 OK"; ctype = "application/json; charset=utf-8"
                    resp = if (op.isEmpty()) {
                        JSONObject().put("ok", false).put("error", "缺少 op").toString()
                    } else {
                        handleOp(op, args)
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
        if (o != "ping" && o != "status" && svc == null) {
            return JSONObject().put("ok", false).put("error", "无障碍服务未连接").toString()
        }
        when (o) {
            "ping" -> return JSONObject().put("ok", true).put("pong", true).toString()
            "status" -> return status()
            "move" -> {
                val dx = args.optDouble("dx", 0.0).toFloat()
                val dy = args.optDouble("dy", 0.0).toFloat()
                val s = svc!!
                if (Looper.myLooper() == Looper.getMainLooper()) {
                    doMove(s, dx, dy)
                } else {
                    val latch = java.util.concurrent.CountDownLatch(1)
                    main.post {
                        doMove(s, dx, dy)
                        latch.countDown()
                    }
                    try {
                        latch.await(300, java.util.concurrent.TimeUnit.MILLISECONDS)
                    } catch (_: Exception) {}
                }
            }
            "click", "tap" -> main.post { doTap(svc!!, 60L) }
            "longpress", "press" -> main.post { doTap(svc!!, 700L) }
            "dblclick", "double" -> main.post {
                doTap(svc!!, 50L)
                main.postDelayed({ doTap(svc!!, 50L) }, 110L)
            }
            "scroll" -> {
                val dy = args.optDouble("dy", 0.0).toFloat()
                main.post { doScroll(svc!!, dy) }
            }
            "back" -> main.post { svc!!.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK) }
            "home" -> main.post { svc!!.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME) }
            "recents", "recent" -> main.post { svc!!.performGlobalAction(AccessibilityService.GLOBAL_ACTION_RECENTS) }
            "show" -> main.post { showCursorOnMain(svc!!) }
            "hide" -> main.post { hideCursorOnMain() }
            else -> return JSONObject().put("ok", false)
                .put("error", "未知指令：" + op).toString()
        }
        val res = JSONObject().put("ok", true).put("op", o)
        if (o == "move") {
            res.put("x", round1(cx)).put("y", round1(cy))
        }
        return res.toString()
    }

    // ---------- 光标与手势 ----------

    private fun doMove(svc: AccessibilityService, dx: Float, dy: Float) {
        if (!visible) showCursorOnMain(svc)
        val dm = svc.resources.displayMetrics
        val w = dm.widthPixels.toFloat()
        val h = dm.heightPixels.toFloat()
        val half = cursorSizePx.coerceAtLeast(1) / 2f
        cx = (cx + dx * speed).coerceIn(half, (w - half).coerceAtLeast(half))
        cy = (cy + dy * speed).coerceIn(half, (h - half).coerceAtLeast(half))
        updateCursorPos()
    }

    private fun doTap(svc: AccessibilityService, duration: Long) {
        if (!visible) showCursorOnMain(svc)
        try {
            val path = Path().apply { moveTo(cx, cy) }
            val stroke = GestureDescription.StrokeDescription(path, 0, duration)
            svc.dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
        } catch (e: Exception) {
            lastError = "手势下发失败：" + (e.message ?: "")
        }
    }

    private fun doScroll(svc: AccessibilityService, dy: Float) {
        if (!visible) showCursorOnMain(svc)
        val dm = svc.resources.displayMetrics
        val h = dm.heightPixels.toFloat()
        val half = dy / 2f
        val y1 = (cy - half).coerceIn(2f, h - 2f)
        val y2 = (cy + half).coerceIn(2f, h - 2f)
        if (kotlin.math.abs(y2 - y1) < 6f) return
        try {
            val path = Path().apply {
                moveTo(cx, y1)
                lineTo(cx, y2)
            }
            val stroke = GestureDescription.StrokeDescription(path, 0, 240)
            svc.dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
        } catch (e: Exception) {
            lastError = "滑动下发失败：" + (e.message ?: "")
        }
    }

    private fun showCursorOnMain(svc: AccessibilityService) {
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
            updateCursorPos()
            lastError = ""
        } catch (e: Exception) {
            lastError = "光标悬浮窗添加失败：" + (e.message ?: "")
        }
    }

    private fun hideCursorOnMain() {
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
                if (!nif.isUp || nif.isLoopback) continue
                for (addr in nif.inetAddresses) {
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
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
<title>腕上鼠标 · 随身智能体</title>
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
<header><b>随身智能体</b> 腕上鼠标<span id="st">连接中…</span></header>
<div id="pad"><div id="hint">在触控区滑动 → 移动手机光标<br>轻点 = 左键 · 按住不动 = 长按</div></div>
<div class="row"><button id="bBack">返回</button><button id="bHome">主页</button><button id="bRec">最近</button></div>
<div class="row"><button id="bClick" class="primary">左键</button><button id="bLong">长按</button><button id="bUp">▲上滑</button><button id="bDown">▼下滑</button></div>
<div class="row"><button id="bDbl" class="small">双击</button><button id="bShow" class="small">显示光标</button><button id="bHide" class="small">隐藏光标</button></div>
<script>
(function(){
  var pad=document.getElementById('pad'), st=document.getElementById('st');
  function send(op, extra){
    var body={op:op};
    if(extra){for(var k in extra){body[k]=extra[k];}}
    return fetch('/cmd',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)})
      .then(function(r){return r.json();})
      .then(function(j){ st.textContent = j.ok ? '已连接' : ('失败：' + (j.error||'')); return j; })
      .catch(function(){ st.textContent='连接断开'; });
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
    if(drag){return;}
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
  pad.addEventListener('pointercancel',endPointer);
  pad.addEventListener('contextmenu',function(e){e.preventDefault();});
  function bind(id,op){document.getElementById(id).addEventListener('click',function(){ send(op); buzz(10); });}
  bind('bClick','click'); bind('bLong','longpress'); bind('bBack','back'); bind('bHome','home');
  bind('bRec','recents'); bind('bShow','show'); bind('bHide','hide'); bind('bDbl','dblclick');
  document.getElementById('bUp').addEventListener('click',function(){ send('scroll',{dy:-360}); buzz(10); });
  document.getElementById('bDown').addEventListener('click',function(){ send('scroll',{dy:360}); buzz(10); });
  send('ping');
  setInterval(function(){ send('ping'); }, 5000);
})();
</script>
</body>
</html>
""".trimIndent()
}