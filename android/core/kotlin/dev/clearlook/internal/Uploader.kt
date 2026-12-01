package dev.clearlook.internal

import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.zip.GZIPOutputStream

/** What the server said, in the terms the sender acts on (sdk/CONTRACT.md). */
internal sealed class Reply {
    object Ok : Reply()
    object Drop : Reply()                          // 400: this batch can never succeed
    object Pause : Reply()                         // 401, 403, or X-Clearlook-Disable: stop 24 hours
    object Split : Reply()                         // 413
    data class Later(val afterMs: Long) : Reply()  // 429 with Retry-After
    object Retry : Reply()                         // 5xx or no network: back off
}

internal interface Transport {
    fun post(path: String, body: ByteArray): Reply
}

internal class HttpTransport(private val host: String, private val key: String, private val app: String, private val sdk: String) : Transport {
    override fun post(path: String, body: ByteArray): Reply {
        var c: HttpURLConnection? = null
        return try {
            c = (URL(host.trimEnd('/') + path).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 15_000
                readTimeout = 20_000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Content-Encoding", "gzip")
                setRequestProperty("X-Clearlook-Key", key)
                setRequestProperty("X-Clearlook-App", app)
                setRequestProperty("X-Clearlook-Sdk", sdk)
            }
            c.outputStream.use { it.write(gzip(body)) }
            val code = c.responseCode
            if (c.getHeaderField("X-Clearlook-Disable") == "true") return Reply.Pause
            val retry = c.getHeaderField("Retry-After")?.toLongOrNull()
            classify(code, retry)
        } catch (_: Throwable) {
            Reply.Retry
        } finally {
            try { c?.disconnect() } catch (_: Throwable) {}
        }
    }

    companion object {
        fun classify(code: Int, retryAfterSec: Long?): Reply = when {
            code in 200..299 -> Reply.Ok
            code == 401 || code == 403 -> Reply.Pause
            code == 413 -> Reply.Split
            code == 429 -> Reply.Later((retryAfterSec ?: 60) * 1000)
            code in 400..499 -> Reply.Drop
            else -> Reply.Retry
        }

        fun gzip(b: ByteArray): ByteArray {
            val out = ByteArrayOutputStream()
            GZIPOutputStream(out).use { it.write(b) }
            return out.toByteArray()
        }
    }
}

/**
 * Sends the queue in batches of up to 50 events: removes what the server took or refused for good,
 * keeps the rest for later. Backs off on failures (2 s doubling to 10 minutes, with jitter); pauses
 * 24 hours when the key, the app or the SDK version is refused.
 */
internal class Sender(
    private val queue: DiskQueue,
    private val transport: Transport,
    private val state: State,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    companion object {
        const val BATCH = 50
        const val DAY = 24 * 60 * 60 * 1000L
    }

    @Volatile var notBefore = 0L
        private set
    private var backoff = 0L

    /** sends what is waiting; returns how many events went */
    @Synchronized fun flush(): Int {
        val now = clock()
        if (now < notBefore || now < state.pausedUntil) return 0
        var sent = 0
        var size = BATCH
        while (true) {
            val lines = queue.peek(size)
            if (lines.isEmpty()) break
            val body = """{"sent_at":"${Ids.iso(clock())}","events":[${lines.joinToString(",")}]}""".toByteArray(Charsets.UTF_8)
            when (val r = transport.post("/api/mobile/v1/batch", body)) {
                Reply.Ok -> { queue.remove(lines.size); sent += lines.size; backoff = 0; size = BATCH }
                Reply.Drop -> { if (lines.size == 1) queue.remove(1) else size = maxOf(1, lines.size / 2) }
                Reply.Split -> { if (lines.size == 1) queue.remove(1) else size = maxOf(1, lines.size / 2) }
                Reply.Pause -> { state.pausedUntil = clock() + DAY; return sent }
                is Reply.Later -> { notBefore = clock() + r.afterMs; return sent }
                Reply.Retry -> { later(); return sent }
            }
        }
        return sent
    }

    private fun later() {
        backoff = if (backoff == 0L) 2_000 else minOf(backoff * 2, 10 * 60 * 1000L)
        notBefore = clock() + backoff + (Math.random() * backoff / 4).toLong()
    }

    /** sends one crash report now (they wait in their own files until this succeeds) */
    fun crash(json: String): Boolean {
        if (clock() < state.pausedUntil) return false
        return when (transport.post("/api/mobile/v1/crash", json.toByteArray(Charsets.UTF_8))) {
            Reply.Ok, Reply.Drop, Reply.Split -> true
            Reply.Pause -> { state.pausedUntil = clock() + DAY; false }
            else -> false
        }
    }
}
