package dev.clearlook.internal

import java.io.File

/** Native (NDK) crashes: the C catcher writes a text report; the next launch turns it into frames. */
internal object Ndk {
    @JvmStatic external fun install(path: String): Boolean
    @JvmStatic external fun crashForTest()

    /** loads the catcher; false when the app was built without it (a wrapper using the sources) */
    fun start(report: File): Boolean = try {
        System.loadLibrary("clearlook-ndk")
        install(report.path)
    } catch (_: Throwable) { false }

    /** the report written by the last crash, as one exception; null when there was none */
    fun read(text: String): Map<String, Any?>? {
        val lines = text.lines().filter { it.isNotBlank() }
        val sig = lines.firstOrNull { it.startsWith("sig ") } ?: return null
        val name = sig.split(' ').getOrNull(2) ?: "SIGNAL"
        val fault = lines.firstOrNull { it.startsWith("fault ") }?.removePrefix("fault ") ?: "0x0"
        val frames = lines.filter { it.startsWith("f ") }.map { l ->
            val p = l.split(' ', limit = 5)
            val pc = p.getOrNull(1)?.removePrefix("0x")?.toULongOrNull(16) ?: 0uL
            val base = p.getOrNull(2)?.removePrefix("0x")?.toULongOrNull(16) ?: 0uL
            val lib = p.getOrNull(3)?.takeIf { it != "-" } ?: ""
            val sym = p.getOrNull(4)?.takeIf { it != "-" } ?: ""
            val short = lib.substringAfterLast('/')
            mapOf(
                "module" to short, "function" to sym, "file" to short, "line" to 0,
                "address" to "0x" + (if (base > 0uL && base <= pc) pc - base else pc).toString(16),
                "in_app" to (short.isNotEmpty() && !short.startsWith("libc.") && !short.startsWith("libart") && !short.startsWith("libclearlook") && lib.contains("/data/")),
            )
        }
        return mapOf("type" to name, "value" to "Native crash ($name) at $fault", "frames" to frames)
    }
}
