package com.pocketagent.pocket_agent

import android.app.*
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings

/** Only SystemUI renders the island. A posted notification does not prove presentation. */
object HyperIsland {
    private const val PREFS = "hyper_island"
    private const val KEY_NATIVE = "native_preferred"
    private const val TEST_ID = 47910
    private const val RESULT_ID = 47911
    private const val CHANNEL = "lumo_island_system_v1"
    const val ACTION_DISMISS_ISLAND = "com.pocketagent.pocket_agent.ACTION_DISMISS_ISLAND"
    @Volatile var taskEnabled = false

    fun isXiaomiFamily() = listOf(Build.BRAND, Build.MANUFACTURER).any { brand ->
        listOf("xiaomi","redmi","poco").any { brand.equals(it, true) }
    }
    private fun prop(key:String):String = try {
        Class.forName("android.os.SystemProperties").getMethod("get", String::class.java)
            .invoke(null,key)?.toString().orEmpty()
    } catch (_:Exception) { "" }

    private fun focus(ctx:Context):Boolean? = try {
        val res=ctx.contentResolver.call(Uri.parse("content://miui.statusbar.notification.public"),
            "canShowFocus",null,Bundle().apply { putString("package",ctx.packageName) })
        if (res?.containsKey("canShowFocus")==true) res.getBoolean("canShowFocus") else null
    } catch (_:Exception) { null }

    fun enabled(ctx:Context) = isXiaomiFamily() &&
        ctx.getSharedPreferences(PREFS,Context.MODE_PRIVATE).getBoolean(KEY_NATIVE,true)

    fun setNativePreferred(ctx:Context, enabled:Boolean) {
        ctx.getSharedPreferences(PREFS,Context.MODE_PRIVATE).edit().putBoolean(KEY_NATIVE,enabled).apply()
        if (!enabled) cancel(ctx)
    }

    private fun manager(ctx:Context) = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private fun channelOpen(ctx:Context,id:String) = Build.VERSION.SDK_INT < 26 ||
        manager(ctx).getNotificationChannel(id)?.importance != NotificationManager.IMPORTANCE_NONE

    fun statusMap(ctx:Context):Map<String,Any> {
        val xiaomi=isXiaomiFamily()
        val version=runCatching { Settings.System.getInt(ctx.contentResolver,"notification_focus_protocol",0) }.getOrDefault(0)
        val feature=prop("persist.sys.feature.island")
        val supported=xiaomi && (feature=="1" || feature.equals("true",true) || (feature.isBlank() && version>=3))
        val grant=if(xiaomi) focus(ctx) else null
        val notifications=manager(ctx).areNotificationsEnabled()
        val control=channelOpen(ctx,TaskNotifier.CHANNEL_CONTROL)
        val test=channelOpen(ctx,CHANNEL)
        val reason=when {
            !xiaomi -> "当前设备不属于小米、Redmi 或 POCO"
            !enabled(ctx) -> "系统超级岛已关闭"
            !notifications -> "请允许 Lumo 发送通知"
            !supported -> "未检测到系统超级岛能力"
            grant==false -> "系统未允许 Lumo 使用焦点通知，请检查系统开关及应用接入资格"
            grant==null -> "系统未返回焦点通知权限状态，可发送测试通知核对"
            !control -> "任务通知渠道已关闭"
            !test -> "超级岛测试通知渠道已关闭"
            else -> "系统能力及焦点通知权限已检测到，显示效果以手机顶部为准"
        }
        return mapOf("xiaomi" to xiaomi,"protocol" to version,"feature" to feature.ifEmpty { "未知" },
            "model" to Build.MODEL, "os" to prop("ro.mi.os.version.incremental").ifEmpty { Build.VERSION.INCREMENTAL },
            "focus" to when(grant){ true->"已允许";false->"未允许";null->"未知" },
            "notificationsGranted" to notifications,"control" to control,"test" to test,
            "canTest" to (supported && notifications && test && enabled(ctx)),
            "modeLabel" to reason)
    }

    fun cancel(ctx:Context) {
        manager(ctx).cancel(TEST_ID)
        manager(ctx).cancel(RESULT_ID)
    }

    private fun post(ctx:Context,id:Int,title:String,text:String,seconds:Int) {
        val nm=manager(ctx)
        if(Build.VERSION.SDK_INT>=26) nm.createNotificationChannel(
            NotificationChannel(CHANNEL,"Lumo 系统超级岛",NotificationManager.IMPORTANCE_DEFAULT))
        val intent=Intent(ctx,MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val open=PendingIntent.getActivity(ctx,id,intent,PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification=Notification.Builder(ctx,CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_pocket).setContentTitle(title).setContentText(text)
            .setContentIntent(open).setAutoCancel(true).setOnlyAlertOnce(true).setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setTimeoutAfter(seconds*1000L)
            .setStyle(Notification.BigTextStyle().bigText(text)).build()
        HyperIslandNotification.attach(ctx,notification,"Lumo",title,text.take(100),seconds)
        nm.notify(id,notification)
    }

    fun result(ctx:Context,text:String,phase:String) {
        if (!enabled(ctx)) return
        Thread {
            runCatching {
                if (enabled(ctx) && focus(ctx)==true && manager(ctx).areNotificationsEnabled()) {
                    post(ctx,RESULT_ID,if(phase=="done") "任务已完成" else "任务异常",text,25)
                }
            }
        }.start()
    }

    fun previewNative(ctx:Context,mode:String):Map<String,Any> {
        val st=statusMap(ctx).toMutableMap()
        if (st["canTest"]!=true) return st
        try {
            post(ctx,TEST_ID,"Lumo 系统测试","请查看手机顶部，测试通知将在 20 秒后自动消失",20)
            st["sentOk"]=true
            Thread.sleep(450)
            st["active"]=manager(ctx).activeNotifications.any { it.id==TEST_ID &&
                it.notification.extras.containsKey("miui.focus.param") }
        } catch(e:Exception) { st["error"]=e.message ?: e.javaClass.simpleName }
        return st
    }

    fun openAppNotificationSettings(ctx: Context): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, ctx.packageName)
                if (ctx !is android.app.Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            ctx.startActivity(intent)
            true
        } catch (_: Throwable) {
            try {
                val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:${ctx.packageName}")
                    if (ctx !is android.app.Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                ctx.startActivity(intent)
                true
            } catch (_: Throwable) {
                false
            }
        }
    }
}
