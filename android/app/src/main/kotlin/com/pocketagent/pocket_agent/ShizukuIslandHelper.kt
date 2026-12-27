package com.pocketagent.pocket_agent

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Parcel
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import rikka.shizuku.Shizuku
import rikka.shizuku.ShizukuBinderWrapper
import rikka.shizuku.SystemServiceHelper
import java.io.File
import java.io.FileOutputStream
import java.lang.reflect.InvocationTargetException
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Shizuku 国行原生灵动岛（超级岛）绕过助手。
 *
 * 原理（参考 Apache-2.0 开源项目 HyperBridge 的 Stardawn XMSF workaround）：
 * 国行 HyperOS 的 XMSF（com.xiaomi.xmsf）会拦截未在小米云端白名单内的第三方焦点通知。
 * 在投递原生岛通知前，通过 Shizuku（shell uid）调用系统防火墙接口将 XMSF 短暂断网，
 * 约 50ms 后投递通知，再过 1s 恢复 XMSF 网络。全程免 Root，不影响其他应用。
 */
object ShizukuIslandHelper {
    private const val TAG = "PocketShizuku"
    private const val SHIZUKU_PKG = "moe.shizuku.privileged.api"
    private const val XMSF_PKG = "com.xiaomi.xmsf"
    private const val OEM_DENY_CHAIN = 9
    private const val RULE_ALLOW = 0
    private const val RULE_DENY = 2

    @Volatile var lastFirewallOk: Boolean? = null
        private set
    @Volatile var lastError: String? = null
        private set

    private val mainHandler = Handler(Looper.getMainLooper())

    fun isSui(): Boolean = try {
        val cls = Class.forName("rikka.sui.Sui")
        cls.getMethod("isSui").invoke(null) as? Boolean ?: false
    } catch (_: Throwable) {
        false
    }

    fun isInstalled(ctx: Context): Boolean {
        if (isSui()) return true
        return try {
            ctx.packageManager.getPackageInfo(SHIZUKU_PKG, 0)
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun isBinderRunning(): Boolean = try {
        Shizuku.pingBinder()
    } catch (_: Throwable) {
        false
    }

    fun isPermissionGranted(): Boolean = try {
        isBinderRunning() && Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
    } catch (_: Throwable) {
        false
    }

    fun isReady(): Boolean = isBinderRunning() && isPermissionGranted()

    /** 请求 Shizuku 授权（必须在主线程发起）。回调保证在主线程且只回调一次。 */
    fun requestPermission(cb: (Boolean) -> Unit) {
        mainHandler.post {
            val finished = AtomicBoolean(false)
            val done: (Boolean) -> Unit = { ok ->
                if (finished.compareAndSet(false, true)) {
                    mainHandler.post { cb(ok) }
                }
            }
            try {
                if (!isBinderRunning()) {
                    done(false)
                    return@post
                }
                if (isPermissionGranted()) {
                    done(true)
                    return@post
                }
                val reqCode = 4173
                val listener = object : Shizuku.OnRequestPermissionResultListener {
                    override fun onRequestPermissionResult(requestCode: Int, grantResult: Int) {
                        if (requestCode != reqCode) return
                        try { Shizuku.removeRequestPermissionResultListener(this) } catch (_: Throwable) {}
                        val ok = grantResult == PackageManager.PERMISSION_GRANTED && isBinderRunning()
                        done(ok)
                    }
                }
                Shizuku.addRequestPermissionResultListener(listener)
                mainHandler.postDelayed({
                    try { Shizuku.removeRequestPermissionResultListener(listener) } catch (_: Throwable) {}
                    done(isPermissionGranted())
                }, 30_000L)
                Shizuku.requestPermission(reqCode)
            } catch (t: Throwable) {
                lastError = "请求 Shizuku 授权异常: ${t.message}"
                done(false)
            }
        }
    }

    /** 打开 Shizuku 应用主界面 */
    fun openShizukuApp(ctx: Context): Boolean {
        return try {
            val intent = ctx.packageManager.getLaunchIntentForPackage(SHIZUKU_PKG)
            if (intent != null) {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ctx.startActivity(intent)
                true
            } else {
                false
            }
        } catch (t: Throwable) {
            lastError = t.message
            false
        }
    }

    /**
     * 从内置 assets 导出 Shizuku 官方安装包并调起系统安装器。
     * 返回值: "launched" | "needInstallPermission" | "failed:..."
     */
    fun installBundledShizuku(ctx: Context): String {
        return try {
            if (Build.VERSION.SDK_INT >= 26 && !ctx.packageManager.canRequestPackageInstalls()) {
                val intent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${ctx.packageName}")
                )
                if (ctx !is android.app.Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ctx.startActivity(intent)
                return "needInstallPermission"
            }
            val dir = ctx.getExternalFilesDir(null) ?: ctx.filesDir
            val outFile = File(dir, "shizuku_v13.6.0_release.apk")
            val expectedBytes = 2_571_773L
            if (!outFile.exists() || outFile.length() != expectedBytes) {
                val tmp = File(dir, "shizuku_install_tmp.apk")
                ctx.assets.open("shizuku.apk").use { input ->
                    tmp.outputStream().use { output ->
                        input.copyTo(output, bufferSize = 64 * 1024)
                        output.flush()
                    }
                }
                val copied = tmp.length()
                if (copied != expectedBytes) {
                    tmp.delete()
                    throw IllegalStateException("内置 Shizuku 包字节数异常（$copied，期望 $expectedBytes）")
                }
                if (outFile.exists()) outFile.delete()
                if (!tmp.renameTo(outFile)) {
                    tmp.copyTo(outFile, overwrite = true)
                    tmp.delete()
                }
            }
            val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.fileprovider", outFile)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                if (ctx !is android.app.Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            ctx.startActivity(intent)
            "launched"
        } catch (t: Throwable) {
            Log.w(TAG, "installBundledShizuku failed", t)
            lastError = t.message
            "failed:${t.message}"
        }
    }

    /** 识别是否为国行澎湃 OS / MIUI ROM */
    fun isCnRom(): Boolean {
        val region = getProp("ro.miui.region", "")
        if (region.isNotBlank()) return region.equals("CN", ignoreCase = true)
        val modDevice = getProp("ro.product.mod_device", "").lowercase()
        if (modDevice.isNotBlank()) {
            val overseas = listOf("_global", "_eea", "_in", "_tw", "_jp", "_kr", "_ru", "_id", "_tr", "_es", "_poco", "global", "eea")
            if (overseas.any { modDevice.contains(it) }) return false
            if (modDevice.endsWith("_cn") || modDevice.contains("cn_")) return true
        }
        val locale = getProp("persist.sys.locale", getProp("ro.product.locale", ""))
        return locale.startsWith("zh-CN")
    }

    fun getProp(key: String, def: String = ""): String = try {
        val cls = Class.forName("android.os.SystemProperties")
        val m = cls.getMethod("get", String::class.java, String::class.java)
        (m.invoke(null, key, def) as? String) ?: def
    } catch (_: Throwable) {
        def
    }

    /**
     * 开启/关闭 XMSF 网络（供 worker 线程同步调用，要求 Shizuku 已授权）。
     * @return true 表示系统成功接受了防火墙规则。
     */
    @Synchronized
    fun setXmsfNetworkingEnabled(ctx: Context, enabled: Boolean): Boolean {
        if (!isReady()) {
            lastFirewallOk = false
            return false
        }
        val uid = try {
            if (Build.VERSION.SDK_INT >= 33) {
                ctx.packageManager.getPackageUid(XMSF_PKG, PackageManager.PackageInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                ctx.packageManager.getPackageUid(XMSF_PKG, 0)
            }
        } catch (e: Exception) {
            // 国际版无 XMSF 包，无需绕过，视为成功（不会阻断原生投递）
            lastFirewallOk = true
            lastError = null
            return true
        }
        val rule = if (enabled) RULE_ALLOW else RULE_DENY

        // 方案 1：ShizukuBinderWrapper 直接 transact Parcel（避开 hidden API 方法反射拦截）
        try {
            transactFirewall("connectivity", "android.net.IConnectivityManager", enabled, rule, uid)
            lastFirewallOk = true
            lastError = null
            Log.i(TAG, "XMSF networking ${if (enabled) "restored" else "blocked"} (transact cm, uid=$uid)")
            return true
        } catch (t: Throwable) {
            Log.w(TAG, "transact connectivity failed: ${t.message}")
        }

        // 方案 2：反射 IConnectivityManager
        try {
            invokeFirewallReflective("connectivity", "android.net.IConnectivityManager\$Stub", enabled, uid, rule)
            lastFirewallOk = true
            lastError = null
            Log.i(TAG, "XMSF networking ${if (enabled) "restored" else "blocked"} (reflect cm, uid=$uid)")
            return true
        } catch (t: Throwable) {
            Log.w(TAG, "reflect connectivity failed: ${t.message}")
        }

        // 方案 3：network_management 服务
        try {
            invokeFirewallReflective("network_management", "android.os.INetworkManagementService\$Stub", enabled, uid, rule)
            lastFirewallOk = true
            lastError = null
            Log.i(TAG, "XMSF networking ${if (enabled) "restored" else "blocked"} (nm, uid=$uid)")
            return true
        } catch (t: Throwable) {
            lastError = t.message ?: t.toString()
            Log.w(TAG, "all firewall backends failed: ${lastError}")
            lastFirewallOk = false
            return false
        }
    }

    private fun transactFirewall(serviceName: String, interfaceToken: String, enabled: Boolean, rule: Int, uid: Int) {
        val raw = SystemServiceHelper.getSystemService(serviceName) ?: throw IllegalStateException("binder null")
        val wrapper = ShizukuBinderWrapper(raw)
        val code = SystemServiceHelper.getTransactionCode(serviceName, "setUidFirewallRule")
        if (code == null || code <= 0) throw IllegalStateException("transaction code null")
        if (!enabled) {
            val chainCode = SystemServiceHelper.getTransactionCode(serviceName, "setFirewallChainEnabled")
            if (chainCode != null && chainCode > 0) {
                val d1 = Parcel.obtain(); val r1 = Parcel.obtain()
                try {
                    d1.writeInterfaceToken(interfaceToken)
                    d1.writeInt(OEM_DENY_CHAIN)
                    d1.writeInt(1)
                    wrapper.transact(chainCode, d1, r1, 0)
                } catch (_: Throwable) {
                } finally {
                    d1.recycle(); r1.recycle()
                }
            }
        }
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        try {
            data.writeInterfaceToken(interfaceToken)
            data.writeInt(OEM_DENY_CHAIN)
            data.writeInt(uid)
            data.writeInt(rule)
            val ok = wrapper.transact(code, data, reply, 0)
            if (!ok) throw IllegalStateException("transact returned false")
            reply.readException()
        } finally {
            data.recycle(); reply.recycle()
        }
    }

    private fun invokeFirewallReflective(serviceName: String, stubClassName: String, enabled: Boolean, uid: Int, rule: Int) {
        val raw = SystemServiceHelper.getSystemService(serviceName) ?: throw IllegalStateException("binder null")
        val wrapper = ShizukuBinderWrapper(raw)
        val stubClass = Class.forName(stubClassName)
        val svc = stubClass.getMethod("asInterface", IBinder::class.java).invoke(null, wrapper)
            ?: throw IllegalStateException("asInterface null")
        val cls = svc.javaClass
        if (!enabled) {
            try {
                cls.getMethod("setFirewallChainEnabled", Int::class.javaPrimitiveType, Boolean::class.javaPrimitiveType)
                    .invoke(svc, OEM_DENY_CHAIN, true)
            } catch (_: Throwable) {}
        }
        try {
            cls.getMethod("setUidFirewallRule", Int::class.javaPrimitiveType, Int::class.javaPrimitiveType, Int::class.javaPrimitiveType)
                .invoke(svc, OEM_DENY_CHAIN, uid, rule)
        } catch (t: InvocationTargetException) {
            throw t.targetException ?: t
        } catch (e1: NoSuchMethodException) {
            cls.getMethod("setFirewallUidRule", Int::class.javaPrimitiveType, Int::class.javaPrimitiveType, Int::class.javaPrimitiveType)
                .invoke(svc, OEM_DENY_CHAIN, uid, rule)
        }
    }
}
