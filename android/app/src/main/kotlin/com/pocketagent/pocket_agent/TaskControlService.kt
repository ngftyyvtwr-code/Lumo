package com.pocketagent.pocket_agent

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/** 前台服务：任务运行期间保持进程与 CPU 唤醒，避免切去游戏/后台后被 ROM 断流杀循环。 */
class TaskControlService : Service() {
    companion object {
        const val ACTION_START = "com.pocketagent.pocket_agent.task.START"
        const val ACTION_UPDATE = "com.pocketagent.pocket_agent.task.UPDATE"
        const val ACTION_STOP = "com.pocketagent.pocket_agent.task.STOP"

        @Volatile
        var instance: TaskControlService? = null
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        TaskNotifier.ensureChannels(this)
    }

    private fun startForegroundSafe(text: String, paused: Boolean) {
        val notif = TaskNotifier.buildRunningNotification(this, text, paused)
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(
                    TaskNotifier.RUNNING_NOTIF_ID,
                    notif,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                )
            } else {
                startForeground(TaskNotifier.RUNNING_NOTIF_ID, notif)
            }
        } catch (_: Exception) {
            try {
                startForeground(TaskNotifier.RUNNING_NOTIF_ID, notif)
            } catch (_: Exception) {
            }
        }
    }

    private fun acquireWakeLock() {
        try {
            if (wakeLock?.isHeld == true) return
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "pocketagent:agent_task").apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) {
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
        } catch (_: Exception) {
        }
        wakeLock = null
    }

    private fun stopEverything() {
        releaseWakeLock()
        TaskMiniWindow.hide(applicationContext)
        val keepIsland = TaskRuntime.keepOverlayOnStop
        TaskRuntime.keepOverlayOnStop = false
        if (!keepIsland) {
            OverlayController.hide(applicationContext)
        }
        try {
            if (Build.VERSION.SDK_INT >= 24) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {
        }
        TaskRuntime.currentToken = ""
        TaskRuntime.isPaused = false
        TaskRuntime.pendingApprovalId = ""
        TaskRuntime.pendingApprovalText = ""
        TaskRuntime.taskMiniWindowEnabled = false
        instance = null
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action ?: ACTION_START) {
            ACTION_START -> {
                val token = intent?.getStringExtra("token") ?: ""
                if (token.isNotEmpty()) TaskRuntime.currentToken = token
                val text = intent?.getStringExtra("text") ?: "任务运行中"
                val overlayEnabled = intent?.getBooleanExtra("overlay", true) ?: true
                TaskRuntime.keepOverlayOnStop = false
                TaskRuntime.isPaused = false
                TaskRuntime.lastStepText = text
                TaskRuntime.taskMiniWindowEnabled = intent?.getBooleanExtra("miniWindow", false) ?: false
                HyperIsland.taskEnabled = overlayEnabled
                HyperIsland.cancel(this)
                startForegroundSafe(text, false)
                if (TaskRuntime.taskMiniWindowEnabled) {
                    TaskMiniWindow.showOrUpdate(this, text, false)
                } else {
                    TaskMiniWindow.hide(this)
                }
                acquireWakeLock()
            }
            ACTION_UPDATE -> {
                val text = intent?.getStringExtra("text") ?: TaskRuntime.lastStepText
                val paused = intent?.getBooleanExtra("paused", false) ?: false
                TaskRuntime.lastStepText = text
                TaskRuntime.isPaused = paused
                TaskNotifier.updateRunningNotification(this, text, paused)
            }
            ACTION_STOP -> {
                stopEverything()
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopEverything()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
