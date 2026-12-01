package dev.clearlook.internal

/** Which contact channel a link opens; the number, address or text is never kept. */
internal object Contact {
    fun channel(url: String): String? {
        val u = url.trim().lowercase()
        val scheme = u.substringBefore(':', "")
        val host = u.substringAfter("://", "").substringBefore('/').substringBefore('?').removePrefix("www.")
        return when {
            scheme == "whatsapp" || ((scheme == "https" || scheme == "http") && (host == "wa.me" || host == "api.whatsapp.com" || host == "chat.whatsapp.com")) -> "whatsapp"
            scheme == "tel" -> "phone"
            scheme == "sms" || scheme == "smsto" -> "sms"
            scheme == "mailto" -> "email"
            scheme == "tg" || ((scheme == "https" || scheme == "http") && (host == "t.me" || host == "telegram.me")) -> "telegram"
            scheme == "fb-messenger" || ((scheme == "https" || scheme == "http") && host == "m.me") -> "messenger"
            else -> null
        }
    }
}
