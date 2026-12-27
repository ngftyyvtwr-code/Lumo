package com.pocketagent.pocket_agent

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** 接收通知栏按钮的显式广播：审批允许/拒绝、停止任务、暂停/继续。 */
class ControlActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val token = intent.getStringExtra("token") ?: ""
        val sourceLabel = intent.getStringExtra("source") ?: "通知栏"
        when (intent.action) {
            HyperIsland.ACTION_DISMISS_ISLAND -> {
                HyperIsland.cancel(context)
                OverlayController.hide(context)
                return
            }
            TaskNotifier.ACTION_APPROVAL_CHOICE -> {
                val approvalId = intent.getStringExtra("approvalId") ?: ""
                val choice = intent.getStringExtra("choice") ?: "deny"
                TaskNotifier.cancelApproval(context, approvalId)
                // 过期审批（任务已换或已结束）不执行
                if (token.isNotEmpty() && TaskRuntime.currentToken.isNotEmpty() &&
                    token != TaskRuntime.currentToken
                ) {
                    return
                }
                TaskRuntime.emit(
                    mapOf(
                        "type" to "approvalChoice",
                        "approvalId" to approvalId,
                        "choice" to choice
                    )
                )
            }
            TaskNotifier.ACTION_STOP_TASK -> {
                if (token.isNotEmpty() && TaskRuntime.currentToken.isNotEmpty() &&
                    token != TaskRuntime.currentToken
                ) {
                    return
                }
                // 与悬浮条停止一致：先通知 Dart 执行 _requestStop，由 Dart 统一收尾（关审批、停前台服务、藏胶囊），
                // 不在接收器里提前 stopService / cancel 4201，避免 Dart 的 _requestStop 又把运行通知重发出来。
                TaskRuntime.emit(
                    mapOf(
                        "type" to "stopTask",
                        "source" to sourceLabel,
                        "token" to token,
                        "lastAgentTouchEndMs" to TaskRuntime.lastAgentTouchEndMs
                    )
                )
            }
            TaskNotifier.ACTION_TOGGLE_PAUSE -> {
                if (token.isNotEmpty() && TaskRuntime.currentToken.isNotEmpty() &&
                    token != TaskRuntime.currentToken
                ) {
                    return
                }
                TaskRuntime.isPaused = !TaskRuntime.isPaused
                TaskNotifier.updateRunningNotification(
                    context,
                    TaskRuntime.lastStepText,
                    TaskRuntime.isPaused
                )
                OverlayController.update(TaskRuntime.lastStepText, TaskRuntime.isPaused)
                TaskRuntime.emit(
                    mapOf(
                        "type" to "pauseChanged",
                        "paused" to TaskRuntime.isPaused
                    )
                )
            }
        }
    }
}
