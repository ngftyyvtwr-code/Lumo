package com.pocketagent.pocket_agent

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

/** 原生侧向 Dart 推送控制事件（通知按钮、悬浮胶囊、暂停状态）的轻量总线。 */
object TaskRuntime {
    @Volatile
    var methodChannel: MethodChannel? = null

    @Volatile
    var currentToken: String = ""

    @Volatile
    var isPaused: Boolean = false

    @Volatile
    var taskMiniWindowEnabled: Boolean = false

    @Volatile
    var lastStepText: String = "任务运行中"

    @Volatile
    var pendingApprovalId: String = ""

    @Volatile
    var pendingApprovalText: String = ""

    /** 智能体最近一次屏幕触摸（无障碍 tap/press/tapText 等）预计结束的时刻（epoch ms），用于防自杀时间窗判定 */
    @Volatile
    var lastAgentTouchEndMs: Long = 0L

    /** stopTaskService(keepOverlay=true) 时保护灵动岛不被前台服务 onDestroy 误撤掉 */
    @Volatile
    var keepOverlayOnStop: Boolean = false

    fun noteAgentTouch(durationMs: Long = 120L) {
        lastAgentTouchEndMs = System.currentTimeMillis() + durationMs.coerceIn(60L, 5000L) + 500L
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    fun emit(map: Map<String, Any?>) {
        mainHandler.post {
            try {
                methodChannel?.invokeMethod("onControlEvent", map)
            } catch (e: Exception) {
                android.util.Log.e(
                    "TaskRuntime",
                    "control event delivery failed (${e.javaClass.simpleName})"
                )
            }
        }
    }
}
