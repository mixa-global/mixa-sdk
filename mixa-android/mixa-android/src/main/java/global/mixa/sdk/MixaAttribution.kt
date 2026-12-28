package global.mixa.sdk

/** Attribution context at one moment. [clickId] is null without an active Mixa click. */
public class MixaAttribution internal constructor(
    public val clickId: String?,
    /** Epoch milliseconds. */
    public val clickedAt: Long?,
    public val utm: Map<String, String>,
    public val visitorId: String,
    public val sessionId: String,
)
