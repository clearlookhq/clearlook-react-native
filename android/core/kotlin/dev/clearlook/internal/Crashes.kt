package dev.clearlook.internal

import java.io.File

/** The last 50 things that happened before a crash: screens, taps, requests, the app's own notes. */
internal class Breadcrumbs(private val max: Int = 50, private val clock: () -> Long = System::currentTimeMillis) {
    private val items = ArrayDeque<Map<String, Any?>>()

    @Synchronized fun add(category: String, message: String, data: Map<String, Any?>? = null) {
        items.addLast(mapOf("ts" to Ids.iso(clock()), "category" to category, "message" to message.take(256), "data" to Events.clean(data)))
        while (items.size > max) items.removeFirst()
    }

    @Synchronized fun all(): List<Map<String, Any?>> = items.toList()
}

/** Turns a Throwable into the crash report's exception chain (sdk/CONTRACT.md). */
internal object Crashes {
    fun exceptions(t: Throwable, appPackage: String): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        var cur: Throwable? = t
        val seen = HashSet<Throwable>()
        while (cur != null && seen.add(cur) && out.size < 5) {
            out.add(
                mapOf(
                    "type" to cur.javaClass.name,
                    "value" to (cur.message ?: "").take(512),
                    "frames" to cur.stackTrace.take(200).map { frame(it, appPackage) },
                ),
            )
            cur = cur.cause
        }
        return out
    }

    fun frames(stack: Array<StackTraceElement>, appPackage: String) = stack.take(200).map { frame(it, appPackage) }

    private val notApp = listOf("java.", "javax.", "kotlin.", "kotlinx.", "android.", "androidx.", "com.android.", "dalvik.", "libcore.", "sun.", "com.google.", "dev.clearlook.", "io.flutter.")

    fun inApp(cls: String, appPackage: String): Boolean =
        (appPackage.isNotEmpty() && cls.startsWith(appPackage.substringBeforeLast('.', appPackage))) || notApp.none { cls.startsWith(it) }

    private fun frame(f: StackTraceElement, appPackage: String) = mapOf(
        "module" to f.className, "function" to f.methodName, "file" to (f.fileName ?: ""), "line" to maxOf(f.lineNumber, 0),
        "in_app" to inApp(f.className, appPackage),
    )

    /** memory left, as a range: never an exact number */
    fun memoryBucket(freeBytes: Long): String = when {
        freeBytes < 64L shl 20 -> "<64MB"
        freeBytes < 256L shl 20 -> "64-256MB"
        freeBytes < 1L shl 30 -> "256MB-1GB"
        else -> ">1GB"
    }
}

/**
 * Crash reports wait as files in their own folder until the server has them. Writing happens at
 * crash time on the crashing thread, so it is one plain file write with nothing else in the way.
 */
internal class CrashFiles(private val dir: File) {
    init { dir.mkdirs() }

    fun write(json: String) {
        try {
            val f = File(dir, "crash-${System.currentTimeMillis()}-${(Math.random() * 1e6).toInt()}.json")
            f.writeText(json, Charsets.UTF_8)
        } catch (_: Throwable) {}
    }

    fun pending(): List<File> = (dir.listFiles { f -> f.name.endsWith(".json") } ?: emptyArray()).sortedBy { it.name }.take(20)
}

/**
 * Watches the main thread: every second it asks the main thread to tick; if no tick comes for 5
 * seconds, that is a freeze (Android's own "app not responding" line), reported once per freeze with
 * the main thread's stack at that moment.
 */
internal class Watchdog(
    private val postToMain: (Runnable) -> Unit,
    private val mainStack: () -> Array<StackTraceElement>,
    private val onFreeze: (durationMs: Long, stack: Array<StackTraceElement>) -> Unit,
    private val thresholdMs: Long = 5_000,
    private val clock: () -> Long = System::currentTimeMillis,
    private val sleep: (Long) -> Unit = { Thread.sleep(it) },
) : Runnable {
    @Volatile private var lastTick = 0L
    @Volatile private var running = true
    @Volatile private var reported = false

    fun stop() { running = false }

    override fun run() {
        lastTick = clock()
        while (running) {
            postToMain(Runnable { lastTick = clock(); reported = false })
            sleep(1_000)
            check()
        }
    }

    /** one step, also for tests */
    fun check() {
        val blocked = clock() - lastTick
        if (blocked >= thresholdMs && !reported) {
            reported = true
            try { onFreeze(blocked, mainStack()) } catch (_: Throwable) {}
        }
    }

    fun tick() { lastTick = clock(); reported = false }
}
