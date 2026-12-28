package global.mixa.sdk.internal

import global.mixa.sdk.MixaConsent
import org.json.JSONArray
import org.json.JSONObject

/** Everything the SDK remembers between launches, apart from the delivery queues. */
internal class State {
    class SentOrder(val key: String, val clickId: String?)

    /** Set only by an explicit setConsent call. */
    var consent: MixaConsent? = null
    var visitorId: String = newId("v")
    var sessionId: String = newId("s")
    var sessionExpiresAt: Long = 0
    var clickId: String? = null
    var clickedAt: Long = 0
    var landingUrl: String? = null
    var landingReferrer: String? = null

    /** Last click reported to the server. */
    var reportedClickId: String? = null
    var utm: Map<String, String> = emptyMap()
    var utmAt: Long = 0
    var orders: List<SentOrder> = emptyList()

    fun toJson(): String = JSONObject()
        .putOpt("consent", consent?.name)
        .put("visitorId", visitorId)
        .put("sessionId", sessionId)
        .put("sessionExpiresAt", sessionExpiresAt)
        .putOpt("clickId", clickId)
        .put("clickedAt", clickedAt)
        .putOpt("landingUrl", landingUrl)
        .putOpt("landingReferrer", landingReferrer)
        .putOpt("reportedClickId", reportedClickId)
        .put("utm", JSONObject(utm))
        .put("utmAt", utmAt)
        .put(
            "orders",
            JSONArray().also { array ->
                orders.forEach { array.put(JSONObject().put("key", it.key).putOpt("clickId", it.clickId)) }
            },
        )
        .toString()

    /** Without consent only the choice itself may be stored. */
    fun consentOnlyJson(): String = JSONObject().putOpt("consent", consent?.name).toString()

    companion object {
        fun parse(text: String?): State {
            val state = State()
            val json = try {
                JSONObject(text ?: return state)
            } catch (_: Exception) {
                return state
            }
            state.consent = MixaConsent.values().firstOrNull { it.name == json.text("consent") }
            state.visitorId = json.text("visitorId") ?: return state
            state.sessionId = json.text("sessionId") ?: state.sessionId
            state.sessionExpiresAt = json.optLong("sessionExpiresAt")
            state.clickId = json.text("clickId")
            state.clickedAt = json.optLong("clickedAt")
            state.landingUrl = json.text("landingUrl")
            state.landingReferrer = json.text("landingReferrer")
            state.reportedClickId = json.text("reportedClickId")
            state.utmAt = json.optLong("utmAt")
            json.optJSONObject("utm")?.let { utm ->
                state.utm = utm.keys().asSequence().associateWith { utm.optString(it) }
            }
            json.optJSONArray("orders")?.let { orders ->
                state.orders = (0 until orders.length()).mapNotNull { orders.optJSONObject(it) }
                    .mapNotNull { order -> order.text("key")?.let { SentOrder(it, order.text("clickId")) } }
            }
            return state
        }

        private fun JSONObject.text(key: String): String? = optString(key).ifEmpty { null }
    }
}
