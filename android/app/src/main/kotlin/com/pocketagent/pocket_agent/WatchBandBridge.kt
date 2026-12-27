package com.pocketagent.pocket_agent

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.xiaomi.xms.wearable.Wearable
import com.xiaomi.xms.wearable.auth.AuthApi
import com.xiaomi.xms.wearable.auth.Permission
import com.xiaomi.xms.wearable.message.MessageApi
import com.xiaomi.xms.wearable.message.OnMessageReceivedListener
import com.xiaomi.xms.wearable.node.Node
import com.xiaomi.xms.wearable.node.NodeApi
import org.json.JSONObject

/**
 * 小米手环互联桥（小米穿戴第三方 App 能力开放 SDK，xms-wearable-lib 1.4）。
 *
 * 小米手环 9 Pro 的快应用没有 fetch/网络能力，只能通过 `system.interconnect`
 * 和「同包名、同签名」的手机 App 通信。所以：
 *   - 手环端快应用「腕上鼠标」的 package = com.pocketagent.pocket_agent，
 *     并且用 PocketAgent 的签名证书签名（sign 目录下的 private.pem / certificate.pem
 *     从 debug.keystore 导出，与 APK 签名一致）；
 *   - 本文件在手机端通过 Wearable SDK 接收手环发来的 JSON 指令（{"op":"move","dx":..}），
 *     转给 [WatchMouse.executeCommand] 执行，再把结果回发给手环。
 *
 * 系统还要求手机上装有并已连接「小米运动健康」(com.mi.health / com.xiaomi.wearable)，
 * 手环和手机用蓝牙配对。
 */
object WatchBandBridge {
    private const val TAG = "WatchBandBridge"
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var appCtx: Context? = null
    @Volatile private var started = false
    @Volatile private var nodeApi: NodeApi? = null
    @Volatile private var messageApi: MessageApi? = null
    @Volatile private var authApi: AuthApi? = null

    @Volatile private var nodeId: String = ""
    @Volatile private var nodeName: String = ""
    @Volatile private var listenerReady = false
    @Volatile private var permissionAsked = false
    @Volatile private var wearAppInstalled: Boolean? = null
    @Volatile private var sdkError: String = ""
    @Volatile private var lastError: String = ""
    @Volatile private var lastRxAt: Long = 0L
    @Volatile private var lastOp: String = ""
    @Volatile private var rxCount: Int = 0

    private val listener = OnMessageReceivedListener { did, data -> onMessage(did, data) }

    private val poll = object : Runnable {
        override fun run() {
            if (!started) return
            if (nodeId.isEmpty() || !listenerReady) refreshNodes()
            main.postDelayed(this, 8000L)
        }
    }

    /** 启动互联桥（幂等）。可在 WatchMouse.start / 无障碍重连 / App 回到前台时重复调用。 */
    fun start(ctx: Context) {
        appCtx = ctx.applicationContext
        if (started) {
            refreshNodes()
            return
        }
        try {
            val c = appCtx!!
            nodeApi = Wearable.getNodeApi(c)
            messageApi = Wearable.getMessageApi(c)
            authApi = Wearable.getAuthApi(c)
        } catch (t: Throwable) {
            sdkError = "小米穿戴 SDK 初始化失败：" + (t.message ?: t.javaClass.simpleName)
            return
        }
        started = true
        sdkError = ""
        refreshNodes()
        main.removeCallbacks(poll)
        main.postDelayed(poll, 8000L)
    }

    /** 停止互联桥（用户关闭手表鼠标时调用）。 */
    fun stop() {
        started = false
        main.removeCallbacks(poll)
        val id = nodeId
        val m = messageApi
        if (id.isNotEmpty() && m != null) {
            try {
                m.removeListener(id)
            } catch (_: Throwable) {}
        }
        listenerReady = false
    }

    /** 查询已连接的小米穿戴设备，并绑定第一台。 */
    private fun refreshNodes() {
        val api = nodeApi ?: return
        if (appCtx == null) return
        try {
            api.connectedNodes
                .addOnSuccessListener { list: List<Node> ->
                    try {
                        if (list.isNotEmpty()) {
                            bindNode(list[0])
                        } else if (nodeId.isEmpty()) {
                            lastError = "未发现已连接的手环（请先在小米运动健康里连接手环）"
                        }
                    } catch (_: Throwable) {}
                }
                .addOnFailureListener { e ->
                    if (nodeId.isEmpty()) lastError = "查询手环失败：" + (e.message ?: "")
                }
        } catch (t: Throwable) {
            sdkError = "查询手环异常：" + (t.message ?: t.javaClass.simpleName)
        }
    }

    private fun bindNode(n: Node) {
        val id = n.id ?: return
        val name = n.name ?: ""
        if (id == nodeId && listenerReady) return
        nodeId = id
        nodeName = name
        val a = authApi
        if (!permissionAsked && a != null) {
            permissionAsked = true
            try {
                a.requestPermission(id, Permission.DEVICE_MANAGER, Permission.NOTIFY)
                    .addOnFailureListener { e ->
                        lastError = "申请手环权限失败：" + (e.message ?: "")
                    }
            } catch (_: Throwable) {}
        }
        val api = nodeApi
        if (api != null) {
            try {
                api.isWearAppInstalled(id)
                    .addOnSuccessListener { installed: Boolean ->
                        wearAppInstalled = installed
                    }
                    .addOnFailureListener { _ -> }
            } catch (_: Throwable) {}
        }
        val m = messageApi ?: return
        try {
            m.addListener(id, listener)
                .addOnSuccessListener {
                    listenerReady = true
                    lastError = ""
                }
                .addOnFailureListener { e ->
                    listenerReady = false
                    lastError = "注册手环消息监听失败：" + (e.message ?: "")
                }
        } catch (t: Throwable) {
            lastError = "注册监听异常：" + (t.message ?: "")
        }
    }

    private fun onMessage(did: String, data: ByteArray) {
        try {
            lastRxAt = System.currentTimeMillis()
            rxCount++
            val text = String(data, Charsets.UTF_8).trim()
            if (text.isEmpty()) return
            val args = if (text.startsWith("{")) JSONObject(text) else JSONObject().put("op", text)
            val op = args.optString("op", args.optString("cmd", ""))
            if (op.isEmpty()) return
            lastOp = op
            val resp = WatchMouse.executeCommand(op, args)
            // move 频率高（~20 次/秒），只在失败时回包；其余指令都回包便于手环显示状态
            if (op.lowercase() != "move") {
                reply(resp)
            } else {
                val ok = try {
                    JSONObject(resp).optBoolean("ok", false)
                } catch (_: Exception) {
                    false
                }
                if (!ok) reply(resp)
            }
        } catch (t: Throwable) {
            lastError = "处理手环消息失败：" + (t.message ?: t.javaClass.simpleName)
        }
    }

    private fun reply(text: String) {
        val m = messageApi ?: return
        val id = nodeId
        if (id.isEmpty()) return
        try {
            m.sendMessage(id, text.toByteArray(Charsets.UTF_8))
                .addOnFailureListener { e -> lastError = "回包失败：" + (e.message ?: "") }
        } catch (_: Throwable) {}
    }

    /** 让手环直接打开「腕上鼠标」快应用（launchWearApp 的 path 形如 "/pages/index"）。 */
    fun launchOnBand(): String {
        val api = nodeApi
        if (api == null || !started) {
            return JSONObject().put("ok", false).put("error", "手环互联桥未启动").toString()
        }
        val id = nodeId
        if (id.isEmpty()) {
            return JSONObject().put("ok", false)
                .put("error", "没有已连接的小米手环：请先在小米运动健康里连接手环，并确认手环快应用已安装").toString()
        }
        return try {
            api.launchWearApp(id, "/pages/index")
            JSONObject().put("ok", true).toString()
        } catch (t: Throwable) {
            JSONObject().put("ok", false).put("error", t.message ?: "打开失败").toString()
        }
    }

    /** 给 WatchMouse.status() 内嵌的手环桥状态。 */
    fun statusJson(): JSONObject {
        val o = JSONObject()
        o.put("started", started)
        o.put("connected", nodeId.isNotEmpty() && listenerReady)
        o.put("node_name", nodeName)
        o.put("listener", listenerReady)
        o.put("rx_count", rxCount)
        o.put("last_op", lastOp)
        wearAppInstalled?.let { o.put("wear_app_installed", it) }
        if (lastError.isNotEmpty()) o.put("error", lastError)
        if (sdkError.isNotEmpty()) o.put("sdk_error", sdkError)
        return o
    }
}