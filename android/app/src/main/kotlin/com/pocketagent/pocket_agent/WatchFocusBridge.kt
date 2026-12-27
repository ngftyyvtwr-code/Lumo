package com.pocketagent.pocket_agent

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Bridges watch commands through the already connected AstroBox plugin. */
object WatchFocusBridge {
    private const val BASE_URL = "http://127.0.0.1:42873"
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val polling = AtomicBoolean(false)

    @Volatile
    private var started = false

    private val poll = object : Runnable {
        override fun run() {
            if (!started) return
            if (polling.compareAndSet(false, true)) {
                io.execute {
                    try {
                        pollOnce()
                    } finally {
                        polling.set(false)
                    }
                }
            }
            main.postDelayed(this, 500L)
        }
    }

    fun start(@Suppress("UNUSED_PARAMETER") context: Context) {
        if (started) return
        started = true
        main.removeCallbacks(poll)
        main.post(poll)
    }

    fun stop() {
        started = false
        main.removeCallbacks(poll)
    }

    private fun pollOnce() {
        try {
            val state = JSONObject()
                .put("running", FocusCaptureService.isRunning)
                .put("paused", FocusCaptureService.isPaused)
            request("POST", "/focus/state", state.toString())

            val response = request("GET", "/watch/commands") ?: return
            val commands = JSONObject(response).optJSONArray("commands") ?: return
            for (index in 0 until commands.length()) {
                val command = commands.optJSONObject(index) ?: continue
                val addr = command.optString("addr")
                val payload = command.optString("payload")
                if (addr.isBlank() || payload.isBlank()) continue

                val reply = FocusCaptureService.handleWatchCommand(payload)
                val body = JSONObject()
                    .put("addr", addr)
                    .put("payload", reply)
                request("POST", "/watch/reply", body.toString())
            }
        } catch (_: Exception) {
            // AstroBox can be stopped or disconnected; the next poll retries.
        }
    }

    private fun request(method: String, path: String, body: String? = null): String? {
        var connection: HttpURLConnection? = null
        return try {
            connection = URL(BASE_URL + path).openConnection() as HttpURLConnection
            connection.requestMethod = method
            connection.connectTimeout = 400
            connection.readTimeout = 400
            connection.setRequestProperty("Accept", "application/json")
            if (body != null) {
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                connection.outputStream.use { output ->
                    output.write(body.toByteArray(Charsets.UTF_8))
                }
            }
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
        } catch (_: Exception) {
            null
        } finally {
            connection?.disconnect()
        }
    }
}
