package com.pocketagent.pocket_agent

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.provider.Settings
import moe.shizuku.server.IShizukuService
import rikka.shizuku.Shizuku
import rikka.shizuku.ShizukuBinderWrapper
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * 深层权限（Shizuku 式）：借用系统的「无线调试」给 Shizuku 授权，再由 Shizuku 给 Lumo 提供 shell（uid 2000）级能力。
 *
 * 流程：系统开发者选项 → 无线调试 → Shizuku App 用 6 位配对码配对启动服务 → 回到 Lumo 点「授权 Lumo」。
 * 授权后 Lumo 可执行：系统级截屏（screencap，不依赖无障碍）、模拟输入（input tap）、修改系统设置（一键开启 Lumo 无障碍）。
 */
object ShizukuSupport {
    const val REQUEST_CODE = 7419
    private const val SHIZUKU_PACKAGE = "moe.shizuku.privileged.api"
    private const val ACCESSIBILITY_COMPONENT =
        "com.pocketagent.pocket_agent/com.pocketagent.pocket_agent.PocketAccessibilityService"

    fun isInstalled(context: Context): Boolean = try {
        context.packageManager.getPackageInfo(SHIZUKU_PACKAGE, 0)
        true
    } catch (_: Throwable) {
        false
    }

    fun isRunning(): Boolean = try {
        Shizuku.pingBinder()
    } catch (_: Throwable) {
        false
    }

    fun isAuthorized(): Boolean = try {
        isRunning() && Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
    } catch (_: Throwable) {
        false
    }

    private fun wirelessDebuggingEnabled(context: Context): Boolean = try {
        Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1
    } catch (_: Throwable) {
        false
    }

    fun status(context: Context): Map<String, Any> {
        val installed = isInstalled(context)
        val running = isRunning()
        val authorized = running && isAuthorized()
        val version = if (running) try {
            Shizuku.getVersion()
        } catch (_: Throwable) {
            0
        } else 0
        val uid = if (running) try {
            Shizuku.getUid()
        } catch (_: Throwable) {
            -1
        } else -1
        return mapOf(
            "ok" to true,
            "installed" to installed,
            "running" to running,
            "authorized" to authorized,
            "version" to version,
            "uid" to uid,
            "wirelessEnabled" to wirelessDebuggingEnabled(context),
        )
    }

    /**
     * 打开系统的「无线调试」页（失败则退回开发者选项）。
     * 返回 "wireless" = 直接打开无线调试页；"development" = 退回到开发者选项页；"failed" = 都打不开。
     */
    fun openWirelessDebugging(context: Context): String {
        val candidates = listOf(
            "wireless" to Intent().setComponent(
                ComponentName("com.android.settings", "com.android.settings.Settings\$WirelessDebuggingActivity")
            ),
            "development" to Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS),
        )
        for ((kind, intent) in candidates) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(intent)
                return kind
            } catch (_: Throwable) {
            }
        }
        return "failed"
    }

    /** 打开 Shizuku；未安装则打开官方下载页。 */
    fun openShizukuOrDownload(context: Context): Boolean {
        if (isInstalled(context)) {
            val launch = try {
                context.packageManager.getLaunchIntentForPackage(SHIZUKU_PACKAGE)
            } catch (_: Throwable) {
                null
            }
            if (launch != null) {
                try {
                    launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(launch)
                    return true
                } catch (_: Throwable) {
                }
            }
        }
        return try {
            val i = Intent(Intent.ACTION_VIEW, Uri.parse("https://shizuku.rikka.app/download/"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(i)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun remoteService(): IShizukuService {
        val binder = Shizuku.getBinder() ?: throw IllegalStateException("Shizuku 服务未运行")
        return IShizukuService.Stub.asInterface(ShizukuBinderWrapper(binder))
    }

    private fun runShell(
        command: String,
        timeoutMs: Long = 8000L,
    ): Triple<ByteArray, ByteArray, Int> {
        val p = remoteService().newProcess(arrayOf("sh", "-c", command), null, null)
        val out = ByteArrayOutputStream()
        val err = ByteArrayOutputStream()
        val tOut = Thread {
            try {
                ParcelFileDescriptor.AutoCloseInputStream(p.getInputStream()).use { it.copyTo(out) }
            } catch (_: Throwable) {
            }
        }
        val tErr = Thread {
            try {
                ParcelFileDescriptor.AutoCloseInputStream(p.getErrorStream()).use { it.copyTo(err) }
            } catch (_: Throwable) {
            }
        }
        tOut.start()
        tErr.start()
        val finished = try {
            p.waitForTimeout(timeoutMs, "MILLISECONDS")
        } catch (_: Throwable) {
            false
        }
        if (!finished) {
            try {
                p.destroy()
            } catch (_: Throwable) {
            }
        }
        tOut.join(1500)
        tErr.join(1500)
        val code = try {
            if (finished) p.exitValue() else -1
        } catch (_: Throwable) {
            -1
        }
        return Triple(out.toByteArray(), err.toByteArray(), code)
    }

    private fun shellBytes(command: String, timeoutMs: Long = 8000L): ByteArray =
        runShell(command, timeoutMs).first

    private fun shellText(command: String): String =
        String(shellBytes(command), Charsets.UTF_8).trim()

    /** 深权自检：验证 shell 身份（uid 2000）+ 系统级截屏（不依赖无障碍）。 */
    fun selfTest(): Map<String, Any> {
        if (!isAuthorized()) return mapOf("ok" to false, "error" to "尚未获得深层权限")
        val started = SystemClock.elapsedRealtime()
        val uidLine = try {
            shellText("id")
        } catch (t: Throwable) {
            return mapOf("ok" to false, "error" to "执行失败：" + (t.message ?: ""))
        }
        val png = try {
            shellBytes("screencap -p")
        } catch (t: Throwable) {
            return mapOf("ok" to false, "error" to "截图失败：" + (t.message ?: ""))
        }
        val bmp = try {
            BitmapFactory.decodeByteArray(png, 0, png.size)
        } catch (_: Throwable) {
            null
        }
        val ms = SystemClock.elapsedRealtime() - started
        if (bmp == null) {
            return mapOf(
                "ok" to false,
                "error" to "未拿到截图（${png.size} 字节）",
                "uid" to uidLine,
                "ms" to ms,
            )
        }
        val w = bmp.width
        val h = bmp.height
        bmp.recycle()
        return mapOf(
            "ok" to true,
            "uid" to uidLine.substringBefore(" ").trim(),
            "width" to w,
            "height" to h,
            "bytes" to png.size,
            "ms" to ms,
        )
    }

    /** 用 shell 权限自动开启 Lumo 无障碍服务（合并已有列表，不覆盖其它无障碍服务）。 */
    fun enableAccessibility(): Map<String, Any> {
        if (!isAuthorized()) return mapOf("ok" to false, "error" to "尚未获得深层权限")
        return try {
            val raw = shellText("settings get secure enabled_accessibility_services")
            val current = if (raw == "null") "" else raw
            val mine = ACCESSIBILITY_COMPONENT
            val next = if (current.split(':').any { it.equals(mine, ignoreCase = true) }) {
                current
            } else if (current.isBlank()) {
                mine
            } else {
                "$current:$mine"
            }
            shellText("settings put secure enabled_accessibility_services '$next'")
            shellText("settings put secure accessibility_enabled 1")
            mapOf("ok" to true, "message" to "已通过深层权限开启 Lumo 无障碍")
        } catch (t: Throwable) {
            mapOf("ok" to false, "error" to "开启失败：" + (t.message ?: ""))
        }
    }

    /**
     * 纯画面采集：无障碍未开启时，用 Shizuku（shell uid 2000）执行 `screencap -p` 截图。
     * 走 shell 通道，不经过 MediaProjection：无录屏/投屏提示、不建虚拟屏、不需要无障碍服务。
     * 返回值 JSON 与 PocketAccessibilityService.takeShot 完全一致（extra: via=shizuku）。
     */
    fun takeShot(context: Context, rect: String?, cb: (String) -> Unit) {
        val deliver: (JSONObject) -> Unit = { o ->
            Handler(Looper.getMainLooper()).post { cb(o.toString()) }
        }
        if (!isRunning()) {
            deliver(
                JSONObject().put("ok", false)
                    .put("error", "无障碍未开启，且 Shizuku 服务未运行：未开启深层权限")
            )
            return
        }
        if (!isAuthorized()) {
            deliver(
                JSONObject().put("ok", false)
                    .put("error", "无障碍未开启，且未开启深层权限（Shizuku 尚未授权 Lumo）")
            )
            return
        }
        Thread {
            try {
                val png = shellBytes("screencap -p", 6000L)
                val bmp = if (png.isNotEmpty()) BitmapFactory.decodeByteArray(png, 0, png.size) else null
                if (bmp == null) {
                    deliver(
                        JSONObject().put("ok", false)
                            .put("error", "Shizuku 截屏未拿到画面（${png.size} 字节）")
                    )
                    return@Thread
                }
                val fullW = bmp.width
                val fullH = bmp.height
                var outBmp = bmp
                var ox = 0
                var oy = 0
                if (!rect.isNullOrBlank()) {
                    val parts = rect.split(",").map { it.trim().toIntOrNull() }
                    if (parts.size != 4 || parts.any { it == null }) {
                        bmp.recycle()
                        deliver(
                            JSONObject().put("ok", false)
                                .put("error", "rect 格式应为 (x1,y1,x2,y2) 且都是整数")
                        )
                        return@Thread
                    }
                    val r1 = parts[0]!!
                    val r2 = parts[1]!!
                    val r3 = parts[2]!!
                    val r4 = parts[3]!!
                    if (r1 < 0 || r2 < 0 || r3 <= r1 || r4 <= r2 || r3 > fullW || r4 > fullH) {
                        bmp.recycle()
                        deliver(
                            JSONObject().put("ok", false).put("code", "rect")
                                .put("error", "rect ($r1,$r2,$r3,$r4) 不合法：需要 0≤x1<x2≤$fullW、0≤y1<y2≤$fullH")
                        )
                        return@Thread
                    }
                    if (r3 - r1 < 16 || r4 - r2 < 16) {
                        bmp.recycle()
                        deliver(
                            JSONObject().put("ok", false).put("code", "rect")
                                .put("error", "rect 太小（至少 16×16 像素）")
                        )
                        return@Thread
                    }
                    try {
                        outBmp = Bitmap.createBitmap(bmp, r1, r2, r3 - r1, r4 - r2)
                        ox = r1
                        oy = r2
                        bmp.recycle()
                    } catch (e: Exception) {
                        bmp.recycle()
                        deliver(JSONObject().put("ok", false).put("error", "截图裁剪失败：${e.message}"))
                        return@Thread
                    }
                }
                val dir = File(context.filesDir, "skydive/shots")
                dir.mkdirs()
                val out = File(dir, "shot_${System.currentTimeMillis()}.jpg")
                var saved = false
                out.outputStream().use { fos ->
                    saved = outBmp.compress(Bitmap.CompressFormat.JPEG, 85, fos)
                }
                val w = outBmp.width
                val h = outBmp.height
                outBmp.recycle()
                if (!saved) {
                    out.delete()
                    deliver(JSONObject().put("ok", false).put("error", "截图保存失败"))
                    return@Thread
                }
                deliver(
                    JSONObject().put("ok", true)
                        .put("path", out.absolutePath)
                        .put("w", w)
                        .put("h", h)
                        .put("x", ox)
                        .put("y", oy)
                        .put("full_w", fullW)
                        .put("full_h", fullH)
                        .put("bytes", out.length())
                        .put("via", "shizuku")
                )
            } catch (t: Throwable) {
                deliver(
                    JSONObject().put("ok", false)
                        .put("error", "Shizuku 截屏失败：${t.message}")
                )
            }
        }.start()
    }
}