package dev.clearlook.reactnative

import android.os.Handler
import android.os.Looper
import com.facebook.react.ReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.uimanager.ViewManager
import dev.clearlook.Clearlook
import dev.clearlook.ClearlookOptions

/** NativeModules.Clearlook: the JavaScript API onto the Android SDK (sdk/CONTRACT.md). */
class ClearlookModule(private val ctx: ReactApplicationContext) : ReactContextBaseJavaModule(ctx) {
    override fun getName() = "Clearlook"

    private fun map(m: ReadableMap?): Map<String, Any?>? = try { m?.toHashMap() } catch (_: Throwable) { null }

    @ReactMethod fun init(key: String, o: ReadableMap?) {
        val opts = map(o) ?: emptyMap()
        Clearlook.init(
            ctx.applicationContext, key,
            ClearlookOptions(
                host = opts["host"] as? String ?: "https://app.clearlook.dev",
                autoScreens = false, // React Native draws in one Activity: navigation names the screens
                crashes = opts["crashes"] as? Boolean ?: true,
                contactTaps = opts["contactTaps"] as? Boolean ?: true,
                kidsMode = opts["kidsMode"] as? Boolean ?: false,
                flushIntervalSec = (opts["flushIntervalSec"] as? Number)?.toInt() ?: 30,
                debug = opts["debug"] as? Boolean,
                wrapper = opts["wrapper"] as? String,
            ),
        )
    }

    @ReactMethod fun track(name: String, props: ReadableMap?) = Clearlook.track(name, map(props))
    @ReactMethod fun screen(name: String, props: ReadableMap?) = Clearlook.screen(name, map(props))
    @ReactMethod fun identify(id: String) = Clearlook.identify(id)
    @ReactMethod fun reset() = Clearlook.reset()
    @ReactMethod fun setConsent(analytics: Boolean, replay: Boolean, identify: Boolean) = Clearlook.setConsent(analytics, replay, identify)
    @ReactMethod fun optOut() = Clearlook.optOut()
    @ReactMethod fun optIn() = Clearlook.optIn()
    @ReactMethod fun isOptedOut(p: Promise) = p.resolve(Clearlook.isOptedOut())
    @ReactMethod fun addBreadcrumb(message: String, props: ReadableMap?) = Clearlook.addBreadcrumb(message, map(props))
    @ReactMethod fun flush() = Clearlook.flush()
    @ReactMethod fun contact(url: String) = Clearlook.contactTapped(url)

    @ReactMethod fun captureError(e: ReadableMap) {
        val m = map(e) ?: return
        @Suppress("UNCHECKED_CAST")
        val frames = (m["frames"] as? List<Map<String, Any?>>) ?: emptyList()
        Clearlook.captureForeign(
            m["type"] as? String ?: "js", m["exceptionType"] as? String ?: "Error", m["message"] as? String ?: "",
            frames, m["fatal"] as? Boolean ?: false, m["props"] as? Map<String, Any?>,
        )
    }

    @ReactMethod fun testCrash() {
        Handler(Looper.getMainLooper()).post { Clearlook.testCrash() }
    }
}

class ClearlookPackage : ReactPackage {
    override fun createNativeModules(ctx: ReactApplicationContext): List<NativeModule> = listOf(ClearlookModule(ctx))
    override fun createViewManagers(ctx: ReactApplicationContext): List<ViewManager<*, *>> = emptyList()
}
