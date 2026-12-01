package dev.clearlook.internal

/** Small key-value storage: SharedPreferences on a phone, a map in tests. */
internal interface Store {
    fun get(key: String): String?
    fun put(key: String, value: String?)
}

internal class MemoryStore : Store {
    private val m = HashMap<String, String>()
    @Synchronized override fun get(key: String) = m[key]
    @Synchronized override fun put(key: String, value: String?) { if (value == null) m.remove(key) else m[key] = value }
}
