package com.pocketagent.pocket_agent

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build

/** 任务控制通知（前台保活通知）与可交互审批通知（通知栏直接点允许/拒绝）。 */
object TaskNotifier {
    const val CHANNEL_EVENTS = "pocket_agent_events"
    const val CHANNEL_CONTROL = "pocket_agent_control"
    // v2 渠道：部分 ROM（如 MagicOS）会把已创建的 DEFAULT 重要度渠道锁死并折叠到静默区，
    // 新渠道确保首次创建即为 HIGH 重要度，保证审批通知置顶展示并带允许/拒绝按钮。
    const val CHANNEL_APPROVAL = "pocket_agent_approval_v2"

    const val RUNNING_NOTIF_ID = 4201
    private const val APPROVAL_TAG = "approval"

    const val ACTION_APPROVAL_CHOICE = "com.pocketagent.pocket_agent.ACTION_APPROVAL_CHOICE"
    const val ACTION_STOP_TASK = "com.pocketagent.pocket_agent.ACTION_STOP_TASK"
    const val ACTION_TOGGLE_PAUSE = "com.pocketagent.pocket_agent.ACTION_TOGGLE_PAUSE"

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val mgr = context.getSystemService(NotificationManager::class.java) ?: return
        mgr.createNotificationChannel(
            NotificationChannel(
                CHANNEL_EVENTS,
                "运行完成与确认提醒",
                NotificationManager.IMPORTANCE_DEFAULT
            )
        )
        mgr.createNotificationChannel(
            NotificationChannel(
                CHANNEL_CONTROL,
                "任务运行状态（保活）",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                setShowBadge(false)
            }
        )
        mgr.createNotificationChannel(
            NotificationChannel(
                CHANNEL_APPROVAL,
                "高危操作审批（可直接点允许/拒绝）",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "智能体遇到支付/密码/转账等敏感操作时，可在此直接允许或拒绝"
            }
        )
    }

    private fun openAppPendingIntent(context: Context): PendingIntent {
        val intent = context.packageManager.getLaunchIntentForPackage(context.packageName)
            ?: Intent(Intent.ACTION_MAIN)
        intent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK)
        return PendingIntent.getActivity(
            context,
            42010,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun broadcastPending(
        context: Context,
        action: String,
        requestCode: Int,
        extras: Map<String, String>
    ): PendingIntent {
        val intent = Intent(context, ControlActionReceiver::class.java).apply {
            this.action = action
            for ((k, v) in extras) putExtra(k, v)
        }
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun baseBuilder(context: Context, channel: String): Notification.Builder {
        val b = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(context, channel)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        b.setSmallIcon(R.drawable.ic_stat_pocket)
        b.setVisibility(Notification.VISIBILITY_PRIVATE)
        b.setContentIntent(openAppPendingIntent(context))
        return b
    }

    fun buildRunningNotification(context: Context, text: String, paused: Boolean): Notification {
        ensureChannels(context)
        val pendingId = TaskRuntime.pendingApprovalId
        if (pendingId.isNotEmpty() && !paused) {
            // 审批挂起时：顶部常驻前台通知直接带「允许 / 拒绝 / 停止任务」按钮。
            // 部分 ROM（如 MagicOS）会把普通重要度审批通知折叠到通知栏底部小图标区，
            // 而前台服务常驻通知永远显示在通知栏顶部，保证一键可达。
            val b = baseBuilder(context, CHANNEL_CONTROL)
                .setContentTitle("随身智能体等待确认（可直接点允许）")
                .setContentText(text)
                .setGroup("pocket_agent_running_fg")
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_SERVICE)
            if (Build.VERSION.SDK_INT >= 24) {
                b.addAction(
                    0,
                    "允许",
                    broadcastPending(
                        context,
                        ACTION_APPROVAL_CHOICE,
                        42021,
                        mapOf(
                            "approvalId" to pendingId,
                            "choice" to "allow",
                            "token" to TaskRuntime.currentToken
                        )
                    )
                )
                b.addAction(
                    0,
                    "拒绝",
                    broadcastPending(
                        context,
                        ACTION_APPROVAL_CHOICE,
                        42022,
                        mapOf(
                            "approvalId" to pendingId,
                            "choice" to "deny",
                            "token" to TaskRuntime.currentToken
                        )
                    )
                )
            }
            b.addAction(
                0,
                "停止任务",
                broadcastPending(
                    context,
                    ACTION_STOP_TASK,
                    42012,
                    mapOf("token" to TaskRuntime.currentToken)
                )
            )
            return b.build().also { n ->
                if (HyperIsland.taskEnabled) HyperIslandNotification.attach(
                    context,n,"Lumo",if (paused) "已暂停" else if (pendingId.isNotEmpty()) "等待确认" else "任务运行中",
                    text.take(100),43200)
            }
        }
        val title = if (paused) "随身智能体已暂停" else "随身智能体运行中"
        val b = baseBuilder(context, CHANNEL_CONTROL)
            .setContentTitle(title)
            .setContentText(text)
            .setGroup("pocket_agent_running_fg")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
        if (Build.VERSION.SDK_INT >= 24) {
            b.addAction(
                0,
                if (paused) "继续" else "暂停",
                broadcastPending(
                    context,
                    ACTION_TOGGLE_PAUSE,
                    42011,
                    mapOf("token" to TaskRuntime.currentToken)
                )
            )
        }
        b.addAction(
            0,
            "停止任务",
            broadcastPending(
                context,
                ACTION_STOP_TASK,
                42012,
                mapOf("token" to TaskRuntime.currentToken)
            )
        )
        return b.build().also { n ->
                if (HyperIsland.taskEnabled) HyperIslandNotification.attach(
                    context,n,"Lumo",if (paused) "已暂停" else if (pendingId.isNotEmpty()) "等待确认" else "任务运行中",
                    text.take(100),43200)
            }
    }

    fun updateRunningNotification(context: Context, text: String, paused: Boolean) {
        if (TaskRuntime.taskMiniWindowEnabled) {
            val miniText = if (TaskRuntime.pendingApprovalId.isNotEmpty()) {
                "等待你确认一项操作"
            } else {
                text
            }
            TaskMiniWindow.showOrUpdate(context, miniText, paused)
        } else {
            TaskMiniWindow.hide(context)
        }
        try {
            val mgr = context.getSystemService(NotificationManager::class.java) ?: return
            mgr.notify(RUNNING_NOTIF_ID, buildRunningNotification(context, text, paused))
        } catch (_: Exception) {
        }
    }

    private fun approvalIntId(approvalId: String): Int {
        val h = (approvalId.hashCode() and 0x7fffffff)
        return 500000 + (h % 90000)
    }

    fun showApproval(
        context: Context,
        approvalId: String,
        title: String,
        body: String,
        token: String,
        allowTurn: Boolean
    ): Boolean {
        return try {
            ensureChannels(context)
            TaskRuntime.pendingApprovalId = approvalId
            TaskRuntime.pendingApprovalText = body
            if (TaskControlService.instance != null) {
                updateRunningNotification(context, "等待确认：$body", false)
            }
            val mgr = context.getSystemService(NotificationManager::class.java) ?: return false
            if (Build.VERSION.SDK_INT >= 33 &&
                context.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                android.content.pm.PackageManager.PERMISSION_GRANTED
            ) {
                android.util.Log.e("TaskNotifier", "showApproval POST_NOTIFICATIONS not granted")
                return false
            }
            val b = baseBuilder(context, CHANNEL_APPROVAL)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .setPriority(Notification.PRIORITY_MAX)
                .setCategory(Notification.CATEGORY_MESSAGE)
                .setGroup("pocket_agent_approval_${approvalIntId(approvalId)}")
                .setTimeoutAfter(32000L)
            val baseExtra = mapOf(
                "approvalId" to approvalId,
                "token" to token
            )
            val reqBase = approvalIntId(approvalId) * 4
            if (Build.VERSION.SDK_INT >= 24) {
                b.addAction(
                    0,
                    "允许",
                    broadcastPending(
                        context,
                        ACTION_APPROVAL_CHOICE,
                        reqBase + 1,
                        baseExtra + mapOf("choice" to "allow")
                    )
                )
                b.addAction(
                    0,
                    "拒绝",
                    broadcastPending(
                        context,
                        ACTION_APPROVAL_CHOICE,
                        reqBase + 2,
                        baseExtra + mapOf("choice" to "deny")
                    )
                )
            }
            if (!allowTurn && Build.VERSION.SDK_INT >= 24) {
                // 对高危确认也提供显式拒绝入口已足够；允许一次/拒绝两个按钮最清晰
            }
            mgr.notify(APPROVAL_TAG, approvalIntId(approvalId), b.build())
            true
        } catch (e: Exception) {
            android.util.Log.e(
                "TaskNotifier",
                "approval notification failed (${e.javaClass.simpleName})"
            )
            false
        }
    }

    fun cancelApproval(context: Context, approvalId: String) {
        try {
            if (TaskRuntime.pendingApprovalId == approvalId) {
                TaskRuntime.pendingApprovalId = ""
                TaskRuntime.pendingApprovalText = ""
                if (TaskControlService.instance != null) {
                    updateRunningNotification(context, TaskRuntime.lastStepText, TaskRuntime.isPaused)
                }
            }
            val mgr = context.getSystemService(NotificationManager::class.java) ?: return
            mgr.cancel(APPROVAL_TAG, approvalIntId(approvalId))
        } catch (_: Exception) {
        }
    }

    fun cancelByNotificationId(context: Context, approvalId: String) {
        cancelApproval(context, approvalId)
    }
}
