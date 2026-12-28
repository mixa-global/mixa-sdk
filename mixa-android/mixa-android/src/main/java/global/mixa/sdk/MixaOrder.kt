package global.mixa.sdk

/**
 * @param orderNumber Your order number, at most 64 characters. Sent only once per number.
 * @param orderValue Order total, greater than 0.
 * @param currency ISO 4217 code such as `AED`.
 * @param couponCode Creator coupon used on the order, if any.
 */
public class MixaOrder @JvmOverloads constructor(
    public val orderNumber: String,
    public val orderValue: Double,
    public val currency: String,
    public val couponCode: String? = null,
    public val items: List<MixaOrderItem> = emptyList(),
)

public class MixaOrderItem @JvmOverloads constructor(
    public val title: String,
    public val price: Double,
    public val quantity: Int = 1,
    public val productId: String? = null,
    public val sku: String? = null,
    public val variantId: String? = null,
    public val vendor: String? = null,
)

/**
 * @property accepted Mixa has received the order.
 * @property queued The order is saved on the device and will be retried automatically.
 * @property deduplicated This order number was already tracked on this device.
 */
public class MixaOrderResult internal constructor(
    public val accepted: Boolean,
    public val queued: Boolean = false,
    public val deduplicated: Boolean = false,
    public val message: String? = null,
) {
    override fun toString(): String =
        "MixaOrderResult(accepted=$accepted, queued=$queued, deduplicated=$deduplicated, message=$message)"
}

public fun interface MixaOrderCallback {
    /** Called on the main thread. */
    public fun onResult(result: MixaOrderResult)
}
