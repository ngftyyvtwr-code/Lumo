package com.pocketagent.pocket_agent

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.max

/**
 * 本机 OCR（ML Kit 中文 + 拉丁，模型已打包进 APK，离线可用）。
 *
 * 给不支持图片输入的纯文本模型（如 deepseek-flash）提供「截图文字回执」：
 * 返回每行文字 + 该行在图片像素坐标里的中心点，模型可据文字理解屏幕，并直接 tap (x,y)。
 * 入参 path 是应用私有目录里的截图文件（skydive/shots/shot_*.jpg 或用户附图）。
 * 返回 JSON：{ok:true, text:"整段文字", lines:[{t:"行文字", x:中心x, y:中心y}], chars, truncated}
 *   或 {ok:false, error:"..."}；识别不到文字时 ok:true 且 lines 为空。
 */
object ScreenOcr {
    private const val MAX_SIDE = 1600
    private const val MAX_LINES = 80
    private const val MAX_CHARS = 2400

    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "lumo-screen-ocr").apply { isDaemon = true }
    }
    private val chinese: TextRecognizer by lazy {
        TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
    }
    private val latin: TextRecognizer by lazy {
        TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    }

    private fun err(msg: String): String =
        JSONObject().put("ok", false).put("error", msg).toString()

    fun recognize(path: String?, cb: (String) -> Unit) {
        val p = path?.trim().orEmpty()
        if (p.isEmpty()) {
            cb(err("缺少图片路径"))
            return
        }
        val f = File(p)
        if (!f.exists()) {
            cb(err("图片不存在：$p"))
            return
        }
        executor.execute {
            var src: Bitmap? = null
            var work: Bitmap? = null
            try {
                src = BitmapFactory.decodeFile(p)
                if (src == null) {
                    cb(err("图片解码失败"))
                    return@execute
                }
                val longest = max(src.width, src.height)
                val scale = if (longest > MAX_SIDE) MAX_SIDE.toFloat() / longest else 1f
                work = if (scale < 1f) {
                    Bitmap.createScaledBitmap(
                        src,
                        (src.width * scale).toInt().coerceAtLeast(1),
                        (src.height * scale).toInt().coerceAtLeast(1),
                        true
                    )
                } else src
                val input = InputImage.fromBitmap(work, 0)
                val zhTask = chinese.process(input)
                val laTask = latin.process(input)
                val zh = try {
                    Tasks.await(zhTask, 8, TimeUnit.SECONDS)
                } catch (_: Throwable) {
                    null
                }
                val la = try {
                    Tasks.await(laTask, 8, TimeUnit.SECONDS)
                } catch (_: Throwable) {
                    null
                }
                val zhText = zh?.text.orEmpty()
                val laText = la?.text.orEmpty()
                // 中文识别结果含汉字时优先用中文模型（数字/英文两套都会认），否则用拉丁模型兜底
                val chosen = when {
                    zhText.any { it.code in 0x4E00..0x9FFF } -> zh
                    laText.isNotBlank() -> la
                    else -> zh
                }
                if (chosen == null) {
                    cb(err("本机文字识别无结果（ML Kit 不可用）"))
                    return@execute
                }
                val inv = if (scale < 1f) 1f / scale else 1f
                val lines = JSONArray()
                val sb = StringBuilder()
                var count = 0
                var truncated = false
                outer@ for (block in chosen.textBlocks) {
                    for (line in block.lines) {
                        val t = line.text.trim()
                        if (t.isEmpty()) continue
                        if (count >= MAX_LINES || sb.length + t.length > MAX_CHARS) {
                            truncated = true
                            break@outer
                        }
                        val b = line.boundingBox
                        val cx = if (b != null) ((b.left + b.right) / 2f * inv).toInt() else 0
                        val cy = if (b != null) ((b.top + b.bottom) / 2f * inv).toInt() else 0
                        lines.put(JSONObject().put("t", t).put("x", cx).put("y", cy))
                        if (sb.isNotEmpty()) sb.append('\n')
                        sb.append(t)
                        count++
                    }
                }
                cb(
                    JSONObject()
                        .put("ok", true)
                        .put("text", sb.toString())
                        .put("lines", lines)
                        .put("chars", sb.length)
                        .put("truncated", truncated)
                        .toString()
                )
            } catch (e: Throwable) {
                cb(err("本机文字识别失败：${e.message ?: e.javaClass.simpleName}"))
            } finally {
                try {
                    if (work != null && work !== src) work.recycle()
                    src?.recycle()
                } catch (_: Throwable) {
                }
            }
        }
    }
}