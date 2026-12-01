package dev.clearlook

/** How Clearlook runs in this app. Every option has a safe default. */
data class ClearlookOptions @JvmOverloads constructor(
    /** your own server when you self-host */
    val host: String = "https://app.clearlook.dev",
    /** record screens on their own: Activities and Fragments */
    val autoScreens: Boolean = true,
    /** catch crashes and freezes */
    val crashes: Boolean = true,
    /** note taps that open WhatsApp, a call, SMS, email, Telegram or Messenger (the channel only) */
    val contactTaps: Boolean = true,
    /** a freeze is the main thread blocked this long */
    val anrThresholdMs: Long = 5_000,
    /** apps for children: no user id and the least crash detail */
    val kidsMode: Boolean = false,
    /** send events this often */
    val flushIntervalSec: Int = 30,
    /** null: debug builds count as debug (kept out of the real numbers) */
    val debug: Boolean? = null,
    /** set by wrappers such as Flutter: "flutter/1.0.0" */
    val wrapper: String? = null,
)
