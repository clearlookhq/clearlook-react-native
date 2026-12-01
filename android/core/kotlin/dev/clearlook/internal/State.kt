package dev.clearlook.internal

/**
 * The few things the SDK remembers between launches, and the rules on them:
 *   install day   the first open's UTC day, kept for days_since_install (no lasting id leaves the phone)
 *   install id    random, replaced every 24 hours, never kept longer
 *   session       a new one after 30 minutes in the background
 *   version       the last version seen, for $app_update
 */
internal class State(private val store: Store, private val clock: () -> Long = System::currentTimeMillis) {
    companion object {
        const val SESSION_IDLE_MS = 30 * 60 * 1000L
        const val INSTALL_ID_MS = 24 * 60 * 60 * 1000L
    }

    /** true on the very first open (and records the install day) */
    @Synchronized fun firstOpen(): Boolean {
        if (store.get("install_day") != null) return false
        store.put("install_day", Ids.day(clock()))
        store.put("install_ms", clock().toString())
        return true
    }

    val installDay: String get() = store.get("install_day") ?: Ids.day(clock())

    val daysSinceInstall: Int
        get() {
            val at = store.get("install_ms")?.toLongOrNull() ?: return 0
            return ((clock() - at) / INSTALL_ID_MS).toInt().coerceAtLeast(0)
        }

    @Synchronized fun installId(): String {
        val now = clock()
        val at = store.get("iid_at")?.toLongOrNull() ?: 0
        var id = store.get("iid")
        if (id == null || now - at >= INSTALL_ID_MS || now < at) {
            id = Ids.v4()
            store.put("iid", id)
            store.put("iid_at", now.toString())
        }
        return id
    }

    private var session: String? = null
    private var sessionStart = 0L
    var lastBackground = 0L
        private set
    private var screens = 0

    /** The session id; a new one when the app comes back after 30 minutes. Returns (id, isNew). */
    @Synchronized fun session(): Pair<String, Boolean> {
        val now = clock()
        val s = session
        if (s != null && (lastBackground == 0L || now - lastBackground < SESSION_IDLE_MS)) return s to false
        session = Ids.v7(now); sessionStart = now; screens = 0; lastBackground = 0
        return session!! to true
    }

    /** the session that just ended, when the app has been away 30 minutes: (id, durationMs, screens) */
    @Synchronized fun endedSession(): Triple<String, Long, Int>? {
        val s = session ?: return null
        if (lastBackground == 0L || clock() - lastBackground < SESSION_IDLE_MS) return null
        return Triple(s, lastBackground - sessionStart, screens)
    }

    @Synchronized fun background() { lastBackground = clock() }
    @Synchronized fun foreground() { if (lastBackground != 0L && clock() - lastBackground < SESSION_IDLE_MS) lastBackground = 0 }
    @Synchronized fun countScreen() { screens++ }

    /** the previous version and build when this launch runs a new one, else null */
    @Synchronized fun updatedFrom(version: String, build: String): Pair<String, String>? {
        val pv = store.get("version"); val pb = store.get("build") ?: ""
        store.put("version", version); store.put("build", build)
        if (pv == null || (pv == version && pb == build)) return null
        return pv to pb
    }

    var optedOut: Boolean
        get() = store.get("opted_out") == "1"
        set(v) = store.put("opted_out", if (v) "1" else null)

    /** the server asked to pause (bad key, another app, a kill switch): until when */
    var pausedUntil: Long
        get() = store.get("paused_until")?.toLongOrNull() ?: 0
        set(v) = store.put("paused_until", v.toString())
}
