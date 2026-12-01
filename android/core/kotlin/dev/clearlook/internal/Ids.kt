package dev.clearlook.internal

import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

internal object Ids {
    private val rnd = SecureRandom()

    /** A UUIDv7: time-ordered, random otherwise. */
    fun v7(nowMs: Long = System.currentTimeMillis()): String {
        val b = ByteArray(16)
        rnd.nextBytes(b)
        for (k in 0 until 6) b[k] = (nowMs ushr (40 - 8 * k)).toByte()
        b[6] = ((b[6].toInt() and 0x0f) or 0x70).toByte()
        b[8] = ((b[8].toInt() and 0x3f) or 0x80).toByte()
        return hex(b)
    }

    /** A random UUIDv4 (the daily install id). */
    fun v4(): String {
        val b = ByteArray(16)
        rnd.nextBytes(b)
        b[6] = ((b[6].toInt() and 0x0f) or 0x40).toByte()
        b[8] = ((b[8].toInt() and 0x3f) or 0x80).toByte()
        return hex(b)
    }

    private fun hex(b: ByteArray): String {
        val h = b.joinToString("") { String.format("%02x", it) }
        return "${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}"
    }

    fun iso(ms: Long): String = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }.format(Date(ms))
    fun day(ms: Long): String = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }.format(Date(ms))
}
