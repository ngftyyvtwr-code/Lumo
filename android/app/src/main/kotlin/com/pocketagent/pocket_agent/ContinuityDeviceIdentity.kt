package com.pocketagent.pocket_agent

import android.content.Context
import android.util.Base64
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.security.SecureRandom

/**
 * Stable per-install identifier for continuity. It is deliberately opaque and
 * stored in noBackupFilesDir, so Android device restore cannot clone it.
 */
object ContinuityDeviceIdentity {
    private const val FILE_NAME = "lumo_continuity_device_id_v1"
    private val lock = Any()
    private val idPattern = Regex("^dev_[A-Za-z0-9_-]{32}$")

    @Throws(IOException::class)
    fun current(context: Context): String = synchronized(lock) {
        val directory = context.noBackupFilesDir
        if (!directory.exists() && !directory.mkdirs()) {
            throw IOException("Could not create continuity identity directory")
        }
        val destination = File(directory, FILE_NAME)
        if (destination.exists()) return@synchronized readAndValidate(destination)

        val random = ByteArray(24)
        SecureRandom().nextBytes(random)
        val token = Base64.encodeToString(
            random,
            Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING,
        )
        val id = "dev_$token"
        val temporary = File.createTempFile("lumo_continuity_", ".tmp", directory)
        try {
            FileOutputStream(temporary).use { output ->
                output.write(id.toByteArray(StandardCharsets.US_ASCII))
                output.fd.sync()
            }
            if (!temporary.renameTo(destination)) {
                if (destination.exists()) return@synchronized readAndValidate(destination)
                throw IOException("Could not persist continuity device identity")
            }
            id
        } finally {
            if (temporary.exists()) temporary.delete()
        }
    }

    @Throws(IOException::class)
    private fun readAndValidate(file: File): String {
        if (file.length() != 36L) throw IOException("Stored continuity device ID is invalid")
        val value = file.readText(StandardCharsets.US_ASCII)
        if (!idPattern.matches(value)) throw IOException("Stored continuity device ID is invalid")
        return value
    }
}
