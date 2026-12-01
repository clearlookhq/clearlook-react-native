package dev.clearlook.internal

/** What the SDK knows about the phone and the app (read once on start). */
internal data class Device(
    val appVersion: String, val appBuild: String, val osVersion: String, val model: String,
    val deviceClass: String, val ramBucket: String, val locale: String, val tz: String, val debug: Boolean,
)

/** Builds events in the shared schema (sdk/CONTRACT.md); properties are cut to the PRD's limits. */
internal class Events(private val state: State, private val sdk: String, private val clock: () -> Long = System::currentTimeMillis) {
    @Volatile var device: Device = Device("", "", "", "", "phone", "", "", "", false)
    @Volatile var screen: String = ""
    @Volatile var network: String = ""
    @Volatile var userId: String? = null

    fun build(name: String, props: Map<String, Any?>?, sessionId: String): Map<String, Any?> {
        val now = clock()
        val d = device
        val e = LinkedHashMap<String, Any?>()
        e["event"] = name
        e["ts"] = Ids.iso(now)
        e["event_id"] = Ids.v7(now)
        e["session_id"] = sessionId
        e["install_id"] = state.installId()
        e["install_day"] = state.installDay
        e["days_since_install"] = state.daysSinceInstall
        e["platform"] = "android"
        e["sdk"] = sdk
        e["app_version"] = d.appVersion
        e["app_build"] = d.appBuild
        e["os"] = "android"
        e["os_version"] = d.osVersion
        e["device_class"] = d.deviceClass
        e["ram_bucket"] = d.ramBucket
        e["model"] = d.model
        e["locale"] = d.locale
        e["tz"] = d.tz
        e["network"] = network
        e["screen"] = screen
        e["debug"] = d.debug
        userId?.let { e["user_id"] = it }
        e["props"] = clean(props)
        return e
    }

    companion object {
        const val MAX_PROPS = 20
        const val MAX_KEY = 64
        const val MAX_STRING = 512
        private val NAME = Regex("^[a-zA-Z0-9_$.:-]{1,64}$")

        fun validName(n: String) = NAME.matches(n)

        /** at most 20 properties; keys up to 64 characters; strings cut at 512; one level of nesting */
        fun clean(props: Map<String, Any?>?, warn: (String) -> Unit = {}): Map<String, Any?> {
            val out = LinkedHashMap<String, Any?>()
            if (props == null) return out
            for ((k, v) in props) {
                if (k.length > MAX_KEY || k.startsWith("$")) { warn("property $k skipped: name too long or reserved"); continue }
                if (out.size >= MAX_PROPS) { warn("property $k dropped: at most $MAX_PROPS a event"); continue }
                value(v, 0)?.let { out[k] = it.v }
            }
            return out
        }

        private class Box(val v: Any?)

        private fun value(v: Any?, depth: Int): Box? = when (v) {
            null -> Box(null)
            is String -> Box(if (v.length > MAX_STRING) v.substring(0, MAX_STRING) else v)
            is Boolean -> Box(v)
            is Number -> Box(v.toDouble())
            is Map<*, *> -> if (depth > 0) null else Box(v.entries.mapNotNull { (k, x) -> value(x, 1)?.let { k.toString().take(MAX_KEY) to it.v } }.toMap())
            is Iterable<*> -> if (depth > 0) null else Box(v.mapNotNull { value(it, 1)?.v })
            is Array<*> -> value(v.toList(), depth)
            else -> Box(v.toString().take(MAX_STRING))
        }
    }
}
