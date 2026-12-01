package dev.clearlook.internal

import java.io.File
import java.io.FileOutputStream

/**
 * Events waiting to be sent, one JSON line each, in a file that survives restarts and crashes.
 * Capped at 5 MB and 10,000 events: past either, the oldest go first. Appends are a single write;
 * removing sent events rewrites a temporary file and renames it over the old one, so a crash mid-way
 * leaves either the old queue or the new one, never half of each.
 */
internal class DiskQueue(private val file: File, private val maxBytes: Long = 5L * 1024 * 1024, private val maxCount: Int = 10_000) {
    private val lock = Any()

    init {
        file.parentFile?.mkdirs()
    }

    fun add(line: String) = synchronized(lock) {
        val one = line.replace('\n', ' ')
        FileOutputStream(file, true).use { it.write((one + "\n").toByteArray(Charsets.UTF_8)) }
        if (file.length() > maxBytes || countUnlocked() > maxCount) trimUnlocked()
    }

    fun peek(n: Int): List<String> = synchronized(lock) {
        if (!file.exists()) return emptyList()
        val out = ArrayList<String>(n)
        file.bufferedReader(Charsets.UTF_8).use { r ->
            while (out.size < n) {
                val l = r.readLine() ?: break
                if (l.isNotBlank()) out.add(l)
            }
        }
        out
    }

    /** drops the first n lines (they were sent) */
    fun remove(n: Int) = synchronized(lock) { rewrite { it.drop(n) } }

    fun count(): Int = synchronized(lock) { countUnlocked() }

    fun clear() = synchronized(lock) { file.delete(); Unit }

    private fun countUnlocked(): Int = if (!file.exists()) 0 else file.bufferedReader().useLines { s -> s.count { it.isNotBlank() } }

    private fun trimUnlocked() {
        rewrite { lines ->
            var keep = lines.takeLast(maxCount)
            var bytes = keep.sumOf { it.toByteArray(Charsets.UTF_8).size + 1L }
            var drop = 0
            while (bytes > maxBytes * 9 / 10 && drop < keep.size) {
                bytes -= keep[drop].toByteArray(Charsets.UTF_8).size + 1L
                drop++
            }
            keep.drop(drop)
        }
    }

    private fun rewrite(f: (List<String>) -> List<String>) {
        if (!file.exists()) return
        val lines = file.readLines(Charsets.UTF_8).filter { it.isNotBlank() }
        val kept = f(lines)
        val tmp = File(file.path + ".tmp")
        tmp.writeText(if (kept.isEmpty()) "" else kept.joinToString("\n", postfix = "\n"), Charsets.UTF_8)
        if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
    }
}
