package global.mixa.sdk

/**
 * Settings for [Mixa.start].
 *
 * @param brandId Mixa brand ID (24 hex characters). Public, safe to ship in the app.
 * @param shopUrl Store domain as registered with Mixa. Required for [Mixa.trackOrder].
 * @param eventsUrl [PRODUCTION_URL], [SANDBOX_URL] or your own https proxy.
 * @param consent Used until the app calls [Mixa.setConsent]; that choice is then remembered.
 * @param attributionDays How long a click ID stays valid (1 to 365).
 * @param affiliateOnly Send events only while the user has an active Mixa click.
 * @param testMode Marks events and orders with `metadata.test = true`.
 * @param debug Writes SDK activity to Logcat under the tag `Mixa`.
 */
public class MixaConfig @JvmOverloads constructor(
    public val brandId: String,
    public val shopUrl: String? = null,
    public val shopId: String? = null,
    public val eventsUrl: String = PRODUCTION_URL,
    public val consent: MixaConsent = MixaConsent.GRANTED,
    attributionDays: Int = 30,
    public val affiliateOnly: Boolean = false,
    public val testMode: Boolean = false,
    public val debug: Boolean = false,
) {
    public val attributionDays: Int = attributionDays.coerceIn(1, 365)

    public companion object {
        public const val PRODUCTION_URL: String = "https://track.mixa.global"
        public const val SANDBOX_URL: String = "https://uat-events.mixaglobal.click"
    }
}

/** While consent is not [GRANTED], nothing is sent and nothing but the choice itself is stored. */
public enum class MixaConsent { GRANTED, PENDING, DENIED }
