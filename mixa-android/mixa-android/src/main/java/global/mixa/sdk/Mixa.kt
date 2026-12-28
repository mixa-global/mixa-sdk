package global.mixa.sdk

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.StrictMode
import android.util.Log
import global.mixa.sdk.internal.DeviceInfo
import global.mixa.sdk.internal.Links
import global.mixa.sdk.internal.MixaClient
import global.mixa.sdk.internal.UrlConnectionHttp
import global.mixa.sdk.internal.VisibleScreens
import java.io.File

/**
 * Mixa attribution and commerce events.
 *
 * Call [start] once from `Application.onCreate`. Every method can be called from any thread, returns
 * without waiting for the network and never throws into the app.
 */
public object Mixa {
    private const val TAG = "Mixa"
    private val BRAND_ID = Regex("^[a-fA-F0-9]{24}$")

    @Volatile
    private var client: MixaClient? = null

    /**
     * Starts the SDK. If that is only possible later, for example after asking for consent, pass the open
     * activity as [context]; otherwise nothing is sent until the next activity opens. Links that launch the app are captured automatically; for links that arrive while
     * an activity is already open, call [handleDeepLink] from `onNewIntent`.
     */
    @JvmStatic
    @Synchronized
    public fun start(context: Context, config: MixaConfig) {
        if (client != null) return
        guarded(Unit) {
            val app = context.applicationContext as Application
            // Two processes sharing one queue would send everything twice.
            if (processName()?.let { it != app.applicationInfo.processName } == true) return

            if (!BRAND_ID.matches(config.brandId)) {
                Log.e(TAG, "Not started: brandId must be 24 hex characters")
                return
            }
            if (!Links.isAllowedEventsUrl(config.eventsUrl)) {
                Log.e(TAG, "Not started: eventsUrl must be an https URL")
                return
            }

            // The saved state is one small file. Reading it here lets clickId be right from the start.
            val policy = StrictMode.allowThreadDiskWrites()
            val started = try {
                MixaClient(
                    config = config,
                    device = deviceInfo(app),
                    // Not included in Android backup, so a restored phone gets its own visitor ID.
                    dir = File(app.noBackupFilesDir, "mixa"),
                    http = UrlConnectionHttp(userAgent()),
                    log = { if (config.debug) Log.d(TAG, it) },
                )
            } finally {
                StrictMode.setThreadPolicy(policy)
            }
            val observer = LifecycleObserver(started)
            app.registerActivityLifecycleCallbacks(observer)
            client = started
            if (context is Activity) observer.onActivityStarted(context)
        }
    }

    /**
     * Reads the Mixa click from a link that opened the app. Routing stays with the app.
     *
     * @return true if the link carried a Mixa click ID.
     */
    @JvmStatic
    public fun handleDeepLink(intent: Intent?): Boolean {
        if (intent?.action != Intent.ACTION_VIEW) return false
        return handleDeepLink(intent.data)
    }

    @JvmStatic
    public fun handleDeepLink(uri: Uri?): Boolean {
        if (uri == null) return false
        return withClient(false) { it.handleLink(uri.toString(), null) }
    }

    /** Tracks a screen. [name] is also attached to the events that follow it. */
    @JvmStatic
    @JvmOverloads
    public fun screen(name: String, properties: Map<String, Any?> = emptyMap()) {
        withClient(Unit) { it.screen(name, properties) }
    }

    @JvmStatic
    @JvmOverloads
    public fun track(event: MixaEvent, properties: Map<String, Any?> = emptyMap()) {
        withClient(Unit) { it.track(event.wireName, properties) }
    }

    /** Tracks a custom event. */
    @JvmStatic
    @JvmOverloads
    public fun track(name: String, properties: Map<String, Any?> = emptyMap()) {
        withClient(Unit) { it.track(name, properties) }
    }

    /**
     * Links activity to a logged-in customer. Use an opaque ID, not an email or phone number.
     * `email` and `phone` in [traits] are hashed with SHA-256 on the device.
     */
    @JvmStatic
    @JvmOverloads
    public fun identify(userId: String, traits: Map<String, Any?> = emptyMap()) {
        withClient(Unit) { it.identify(userId, traits) }
    }

    /**
     * Reports an order from the app. Mixa keeps it pending until your server or an admin confirms it.
     * If your server already posts orders to the Mixa webhook, send it [clickId] instead.
     */
    @JvmStatic
    @JvmOverloads
    public fun trackOrder(order: MixaOrder, callback: MixaOrderCallback? = null) {
        val deliver: (MixaOrderResult) -> Unit = { result ->
            if (callback != null) Handler(Looper.getMainLooper()).post { callback.onResult(result) }
        }
        val current = client
        if (current == null) {
            warnNotStarted()
            deliver(MixaOrderResult(accepted = false, message = "Mixa is not started"))
            return
        }
        guarded(Unit) { current.trackOrder(order, deliver) }
    }

    /** Active click ID, or null. Send it to your server with the order. */
    @JvmStatic
    public val clickId: String?
        get() = withClient(null) { it.clickId() }

    @JvmStatic
    public val attribution: MixaAttribution?
        get() = withClient(null) { it.attribution() }

    @JvmStatic
    public fun clearClickId() {
        withClient(Unit) { it.clearClickId() }
    }

    /** Adds the active click to a link to your own website, so attribution survives a WebView or browser. */
    @JvmStatic
    public fun decorateUrl(url: String): String = withClient(url) { it.decorateUrl(url) }

    /** Current consent, or null before [start]. */
    @JvmStatic
    public val consent: MixaConsent?
        get() = client?.consent()

    /** The choice is remembered and overrides [MixaConfig.consent] on later launches. */
    @JvmStatic
    public fun setConsent(consent: MixaConsent) {
        withClient(Unit) { it.setConsent(consent) }
    }

    /** Sends queued events now. Not normally needed. */
    @JvmStatic
    public fun flush() {
        withClient(Unit) { it.flush() }
    }

    /** Denies consent and deletes everything the SDK stored on this device. */
    @JvmStatic
    public fun forget() {
        withClient(Unit) { it.forget() }
    }

    private inline fun <T> withClient(fallback: T, block: (MixaClient) -> T): T {
        val current = client
        if (current == null) {
            warnNotStarted()
            return fallback
        }
        return guarded(fallback) { block(current) }
    }

    private fun warnNotStarted() {
        Log.w(TAG, "Ignored: call Mixa.start() in Application.onCreate first")
    }

    /** Tracking must never crash the host app. */
    private inline fun <T> guarded(fallback: T, block: () -> T): T = try {
        block()
    } catch (e: Exception) {
        Log.e(TAG, "Unexpected error", e)
        fallback
    }

    /** Null if unknown. */
    private fun processName(): String? =
        if (Build.VERSION.SDK_INT >= 28) {
            Application.getProcessName()
        } else {
            guarded(null) {
                File("/proc/self/cmdline").readText().substringBefore('\u0000').trim().ifEmpty { null }
            }
        }

    private fun deviceInfo(app: Application): DeviceInfo {
        val version = guarded(null) {
            app.packageManager.getPackageInfo(app.packageName, 0).versionName
        }
        return DeviceInfo(
            type = if (app.resources.configuration.smallestScreenWidthDp >= 600) "tablet" else "mobile",
            osVersion = Build.VERSION.RELEASE.orEmpty(),
            model = Build.MODEL.orEmpty(),
            appVersion = version,
        )
    }

    /** The platform agent names the OS and model, which Mixa uses to recognise the device. */
    private fun userAgent(): String {
        val platform = System.getProperty("http.agent")
            ?: "Dalvik/2.1.0 (Linux; U; Android ${Build.VERSION.RELEASE}; ${Build.MODEL})"
        return "$platform MixaSDK/${BuildConfig.SDK_VERSION}".filter { it in ' '..'~' }
    }

    private class LifecycleObserver(
        private val client: MixaClient,
    ) : Application.ActivityLifecycleCallbacks {
        private val visible = VisibleScreens<Activity>()

        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
            // A recreated activity, or one reopened from Recents, still holds its old link. Reading it
            // again could replace a newer click.
            val intent = activity.intent ?: return
            val fromHistory = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
            if (savedInstanceState != null || fromHistory || intent.action != Intent.ACTION_VIEW) return
            val link = intent.dataString ?: return
            guarded(Unit) { client.handleLink(link, activity.referrer?.toString()) }
        }

        override fun onActivityStarted(activity: Activity) {
            if (visible.show(activity)) guarded(Unit) { client.onForeground() }
        }

        override fun onActivityStopped(activity: Activity) {
            if (visible.hide(activity) && !activity.isChangingConfigurations) guarded(Unit) { client.onBackground() }
        }

        /** Also counts an activity that was already open when the SDK started. */
        override fun onActivityResumed(activity: Activity) = onActivityStarted(activity)
        override fun onActivityPaused(activity: Activity) = Unit
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
        override fun onActivityDestroyed(activity: Activity) = Unit
    }
}
