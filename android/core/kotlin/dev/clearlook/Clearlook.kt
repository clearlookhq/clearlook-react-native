package dev.clearlook

import android.app.Activity
import android.app.ActivityManager
import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import dev.clearlook.internal.Breadcrumbs
import dev.clearlook.internal.Contact
import dev.clearlook.internal.CrashFiles
import dev.clearlook.internal.Crashes
import dev.clearlook.internal.Device
import dev.clearlook.internal.DiskQueue
import dev.clearlook.internal.Events
import dev.clearlook.internal.HttpTransport
import dev.clearlook.internal.Json
import dev.clearlook.internal.Ndk
import dev.clearlook.internal.Sender
import dev.clearlook.internal.State
import dev.clearlook.internal.Store
import dev.clearlook.internal.Watchdog
import java.io.File
import java.security.MessageDigest
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/**
 * Clearlook for Android: who uses the app, where it breaks, and who taps to contact you.
 *
 *   Clearlook.init(this, "pk_live_...")           in Application.onCreate
 *   Clearlook.track("order_placed", mapOf("value" to 5000, "currency" to "NGN"))
 *
 * No advertising ID, no device ID: a random install id that changes every day. Nothing here can
 * crash or slow the app: every call is wrapped, and all the work runs on one background thread.
 */
object Clearlook {
    const val VERSION = "0.0.1"
    private const val TAG = "Clearlook"

    @Volatile private var engine: Engine? = null

    @JvmStatic @JvmOverloads
    fun init(context: Context, key: String, options: ClearlookOptions = ClearlookOptions()) = safe {
        if (engine != null) return@safe // later calls are ignored
        val start = SystemClock.elapsedRealtime()
        engine = Engine(context.applicationContext as Application, key, options).also { it.start() }
        if (engine?.debug == true) Log.d(TAG, "started in ${SystemClock.elapsedRealtime() - start} ms")
    }

    @JvmStatic @JvmOverloads
    fun track(name: String, props: Map<String, Any?>? = null) = safe { engine?.track(name, props) }

    @JvmStatic @JvmOverloads
    fun screen(name: String, props: Map<String, Any?>? = null) = safe { engine?.screen(name, props) }

    /** link events to your own user id (after login); off unless you call it */
    @JvmStatic fun identify(userId: String) = safe { engine?.identify(userId) }

    @JvmStatic fun reset() = safe { engine?.reset() }

    @JvmStatic @JvmOverloads
    fun setConsent(analytics: Boolean = true, replay: Boolean = false, identify: Boolean = false) = safe { engine?.consent(analytics, identify) }

    @JvmStatic fun optOut() = safe { engine?.optOut(true) }
    @JvmStatic fun optIn() = safe { engine?.optOut(false) }
    @JvmStatic fun isOptedOut(): Boolean = engine?.state?.optedOut ?: false

    @JvmStatic @JvmOverloads
    fun captureError(error: Throwable, props: Map<String, Any?>? = null) = safe { engine?.captureError(error, props) }

    @JvmStatic @JvmOverloads
    fun addBreadcrumb(message: String, props: Map<String, Any?>? = null) = safe { engine?.crumbs?.add("custom", message, props) }

    @JvmStatic
    fun purchase(amount: Double, currency: String, productId: String) =
        safe { engine?.track("\$purchase", mapOf("amount" to amount, "currency" to currency, "product_id" to productId, "store" to "app")) }

    @JvmStatic fun flush() = safe { engine?.flushSoon() }

    /** a deliberate crash, to check setup; only in debug builds */
    @JvmStatic fun testCrash() {
        val e = engine ?: return
        if (!e.debug) { Log.w(TAG, "testCrash() works in debug builds only"); return }
        e.testCrashNext = true
        throw RuntimeException("Clearlook test crash: this is supposed to happen")
    }

    /** a link the app opened itself: a contact link records its channel */
    @JvmStatic fun contactTapped(url: String) = safe { engine?.contact(url) }

    /** opens a contact link (WhatsApp, call, SMS, email, Telegram) and records the channel only */
    @JvmStatic fun openContact(context: Context, url: String) {
        contactTapped(url)
        val i = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(i)
    }

    /** for wrappers (Flutter, React Native): a non-JVM error, already split into frames */
    @JvmStatic
    fun captureForeign(type: String, exceptionType: String, message: String, frames: List<Map<String, Any?>>, fatal: Boolean, props: Map<String, Any?>?) =
        safe { engine?.captureForeign(type, exceptionType, message, frames, fatal, props) }

    private inline fun safe(f: () -> Unit) {
        try { f() } catch (t: Throwable) { try { Log.w(TAG, "ignored: ${t.message}") } catch (_: Throwable) {} }
    }
}

private class Prefs(context: Context) : Store {
    private val p = context.getSharedPreferences("dev.clearlook", Context.MODE_PRIVATE)
    override fun get(key: String): String? = p.getString(key, null)
    override fun put(key: String, value: String?) { p.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply() }
}

internal class Engine(private val app: Application, key: String, private val o: ClearlookOptions) {
    private val io: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "clearlook").apply { isDaemon = true; priority = Thread.MIN_PRIORITY } }
    val state = State(Prefs(app))
    val debug = o.debug ?: ((app.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0)
    private val sdk = (o.wrapper?.let { "$it+" } ?: "") + "android/" + Clearlook.VERSION
    private val events = Events(state, sdk)
    val crumbs = Breadcrumbs()
    private val dir = File(app.noBackupFilesDir, "clearlook")
    private val queue = DiskQueue(File(dir, "queue.jsonl"))
    private val crashFiles = CrashFiles(File(dir, "crashes"))
    private val sender = Sender(queue, HttpTransport(o.host, key, app.packageName, sdk), state)
    private val main = Handler(Looper.getMainLooper())
    private var started = 0
    private var foregroundAt = 0L
    private var analytics = true
    private var identifyOk = true
    @Volatile var testCrashNext = false
    private var watchdog: Watchdog? = null

    fun start() {
        // what costs time runs on the background thread; init only registers callbacks
        app.registerActivityLifecycleCallbacks(Lifecycle())
        if (o.crashes) {
            installCrashHandler()
            // native crashes: last launch's report first, then a fresh empty file for this one
            val ndk = File(dir, "ndk-crash.txt")
            dir.mkdirs()
            val last = try { if (ndk.exists() && ndk.length() > 0) ndk.readText() else null } catch (_: Throwable) { null }
            last?.let { text -> Ndk.read(text)?.let { ex -> crashFiles.write(report("ndk", listOf(ex), false, false)) } }
            Ndk.start(ndk)
        }
        io.execute {
            events.device = device()
            events.network = network()
            if (state.firstOpen()) record("\$install", mapOf("store" to installer()))
            state.updatedFrom(events.device.appVersion, events.device.appBuild)?.let { (v, b) ->
                record("\$app_update", mapOf("previous_version" to v, "previous_build" to b))
            }
            sendCrashes()
        }
        io.scheduleWithFixedDelay({ tick() }, o.flushIntervalSec.toLong(), o.flushIntervalSec.toLong(), TimeUnit.SECONDS)
        if (o.crashes) {
            watchdog = Watchdog({ main.post(it) }, { Looper.getMainLooper().thread.stackTrace }, { ms, stack -> freeze(ms, stack) }, o.anrThresholdMs)
            Thread(watchdog, "clearlook-watchdog").apply { isDaemon = true; priority = Thread.MIN_PRIORITY }.start()
        }
    }

    private fun tick() { try { sender.flush(); sendCrashes() } catch (_: Throwable) {} }
    fun flushSoon() { io.execute { tick() } }

    /** every event goes through here, on the background thread */
    private fun record(name: String, props: Map<String, Any?>?) {
        if (state.optedOut || !analytics) return
        val (sid, fresh) = state.session()
        if (fresh && name != "\$session_start") queue.add(Json.write(events.build("\$session_start", null, sid)))
        queue.add(Json.write(events.build(name, props, sid)))
        if (queue.count() >= Sender.BATCH) sender.flush()
    }

    fun track(name: String, props: Map<String, Any?>?) {
        if (!Events.validName(name)) { if (debug) Log.w("Clearlook", "event name \"$name\" is not allowed"); return }
        if (debug && (props?.size ?: 0) > Events.MAX_PROPS) Log.w("Clearlook", "\"$name\" has over ${Events.MAX_PROPS} properties; the rest are dropped")
        io.execute { record(name, props) }
    }

    fun screen(name: String, props: Map<String, Any?>?) {
        val n = name.take(128)
        if (n.isEmpty() || n == events.screen) return // rotation or a rebuild shows the same screen: once only
        val previous = events.screen
        events.screen = n
        crumbs.add("screen", n)
        state.countScreen()
        io.execute { record("\$screen", (props ?: emptyMap()) + mapOf("name" to n, "previous" to previous)) }
    }

    fun identify(id: String) {
        if (o.kidsMode || !identifyOk) return
        val v = sha256(id)
        events.userId = v
        io.execute { record("\$identify", mapOf("user_id" to v)) }
    }

    fun reset() { events.userId = null }
    fun consent(analytics: Boolean, identify: Boolean) { this.analytics = analytics; this.identifyOk = identify; if (!identify) events.userId = null }
    fun optOut(out: Boolean) { state.optedOut = out; if (out) io.execute { queue.clear() } }

    fun contact(url: String) {
        if (!o.contactTaps) return
        val ch = Contact.channel(url) ?: return
        crumbs.add("contact", ch)
        io.execute { record("\$contact", mapOf("channel" to ch, "screen" to events.screen)) }
    }

    /* ── crashes ── */

    private fun report(type: String, exceptions: List<Map<String, Any?>>, handled: Boolean, test: Boolean, durationMs: Long = 0): String {
        val sid = state.session().first
        val base = events.build("", null, sid).toMutableMap()
        base.remove("event"); base.remove("props")
        base["type"] = type
        base["handled"] = handled
        base["test"] = test
        if (durationMs > 0) base["duration_ms"] = durationMs
        base["exceptions"] = exceptions
        base["breadcrumbs"] = if (o.kidsMode) emptyList() else crumbs.all()
        base["free_memory_bucket"] = Crashes.memoryBucket(Runtime.getRuntime().let { it.maxMemory() - (it.totalMemory() - it.freeMemory()) })
        return Json.write(base)
    }

    private fun installCrashHandler() {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { t, e ->
            try {
                if (!state.optedOut) crashFiles.write(report(if (e is OutOfMemoryError) "oom" else "jvm", Crashes.exceptions(e, app.packageName), false, testCrashNext))
            } catch (_: Throwable) {}
            previous?.uncaughtException(t, e)
        }
    }

    fun captureError(e: Throwable, props: Map<String, Any?>?) {
        if (state.optedOut) return
        val json = report("error", Crashes.exceptions(e, app.packageName), true, false)
        io.execute { crashFiles.write(json); sendCrashes() }
    }

    fun captureForeign(type: String, exceptionType: String, message: String, frames: List<Map<String, Any?>>, fatal: Boolean, props: Map<String, Any?>?) {
        if (state.optedOut) return
        val ex = listOf(mapOf("type" to exceptionType.take(200), "value" to message.take(512), "frames" to frames.take(200)))
        val json = report(type, ex, !fatal, false)
        io.execute { crashFiles.write(json); sendCrashes() }
    }

    private fun freeze(ms: Long, stack: Array<StackTraceElement>) {
        if (state.optedOut || debugger()) return
        val ex = listOf(mapOf("type" to "ApplicationNotResponding", "value" to "The main thread was blocked for ${ms / 1000} seconds", "frames" to Crashes.frames(stack, app.packageName)))
        val json = report("anr", ex, false, false, ms)
        io.execute { crashFiles.write(json); sendCrashes() }
    }

    private fun debugger() = android.os.Debug.isDebuggerConnected()

    private fun sendCrashes() {
        for (f in crashFiles.pending()) {
            val ok = try { sender.crash(f.readText()) } catch (_: Throwable) { false }
            if (ok) f.delete() else break
        }
    }

    /* ── the phone and the app ── */

    private fun device(): Device {
        val pm = app.packageManager
        val info = try { pm.getPackageInfo(app.packageName, 0) } catch (_: Throwable) { null }
        val build = if (info == null) "" else if (Build.VERSION.SDK_INT >= 28) info.longVersionCode.toString() else @Suppress("DEPRECATION") info.versionCode.toString()
        val mem = ActivityManager.MemoryInfo().also { (app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(it) }.totalMem
        val gb = mem / (1024.0 * 1024 * 1024)
        val ram = when { gb <= 2.1 -> "≤2GB"; gb <= 4.1 -> "2-4"; gb <= 8.1 -> "4-8"; else -> ">8" }
        val tablet = app.resources.configuration.smallestScreenWidthDp >= 600
        val loc = Locale.getDefault()
        return Device(
            appVersion = info?.versionName ?: "", appBuild = build, osVersion = Build.VERSION.RELEASE ?: "",
            model = "${Build.MANUFACTURER} ${Build.MODEL}".trim().take(64), deviceClass = if (tablet) "tablet" else "phone", ramBucket = ram,
            locale = if (loc.country.isNotEmpty()) "${loc.language}-${loc.country}" else loc.language, tz = TimeZone.getDefault().id, debug = debug,
        )
    }

    private fun network(): String = try {
        val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = if (Build.VERSION.SDK_INT >= 23) cm.getNetworkCapabilities(cm.activeNetwork) else null
        when {
            caps == null -> "offline"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            else -> "other"
        }
    } catch (_: Throwable) { "" }

    private fun installer(): String = try {
        val p = if (Build.VERSION.SDK_INT >= 30) app.packageManager.getInstallSourceInfo(app.packageName).installingPackageName
        else @Suppress("DEPRECATION") app.packageManager.getInstallerPackageName(app.packageName)
        if (p == "com.android.vending") "play" else "other"
    } catch (_: Throwable) { "other" }

    private fun sha256(s: String): String = MessageDigest.getInstance("SHA-256").digest(s.toByteArray()).joinToString("") { String.format("%02x", it) }

    /* ── foreground, background and screens ── */

    private inner class Lifecycle : Application.ActivityLifecycleCallbacks {
        private var cold = true

        override fun onActivityStarted(a: Activity) {
            if (started++ == 0) {
                state.foreground()
                foregroundAt = SystemClock.elapsedRealtime()
                val coldNow = cold
                cold = false
                val startMs = if (coldNow && Build.VERSION.SDK_INT >= 24) SystemClock.elapsedRealtime() - android.os.Process.getStartElapsedRealtime() else 0
                io.execute {
                    events.network = network()
                    state.endedSession()?.let { (sid, dur, screens) ->
                        queue.add(Json.write(events.build("\$session_end", mapOf("duration_ms" to dur, "screens" to screens), sid)))
                    }
                    record("\$app_open", if (coldNow) mapOf("cold" to true, "start_ms" to startMs) else mapOf("cold" to false))
                }
            }
        }

        override fun onActivityResumed(a: Activity) {
            if (o.autoScreens) Clearlook.screen(name(a))
            if (o.autoScreens) fragments(a)
        }

        override fun onActivityStopped(a: Activity) {
            if (--started == 0) {
                val fg = SystemClock.elapsedRealtime() - foregroundAt
                state.background()
                io.execute { record("\$app_background", mapOf("foreground_ms" to fg)); sender.flush() }
            }
        }

        override fun onActivityCreated(a: Activity, b: Bundle?) {}
        override fun onActivityPaused(a: Activity) {}
        override fun onActivitySaveInstanceState(a: Activity, b: Bundle) {}
        override fun onActivityDestroyed(a: Activity) {}
    }

    private val watched = java.util.WeakHashMap<Activity, Boolean>()

    /** Fragments, when the app uses AndroidX Fragments (seen at run time; nothing is added to the app) */
    private fun fragments(a: Activity) {
        if (watched.containsKey(a)) return
        watched[a] = true
        try {
            val fa = a as? androidx.fragment.app.FragmentActivity ?: return
            fa.supportFragmentManager.registerFragmentLifecycleCallbacks(object : androidx.fragment.app.FragmentManager.FragmentLifecycleCallbacks() {
                override fun onFragmentResumed(fm: androidx.fragment.app.FragmentManager, f: androidx.fragment.app.Fragment) {
                    if (f.isVisible && f.javaClass.simpleName.isNotEmpty() && !f.javaClass.name.startsWith("androidx.")) Clearlook.screen(clean(f.javaClass.simpleName, "Fragment"))
                }
            }, true)
        } catch (_: Throwable) {} // no AndroidX Fragments in this app
    }

    private fun name(a: Activity) = clean(a.javaClass.simpleName, "Activity")
    private fun clean(n: String, suffix: String) = n.removeSuffix(suffix).ifEmpty { n }
}
