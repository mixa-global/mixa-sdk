package global.mixa.sdk

/** Standard commerce events. Use [Mixa.track] with a string for anything else. */
public enum class MixaEvent(internal val wireName: String) {
    PRODUCT_VIEW("product_view"),
    COLLECTION_VIEW("collection_view"),
    ADD_TO_CART("add_to_cart"),
    REMOVE_FROM_CART("remove_from_cart"),
    CHECKOUT_STARTED("checkout_started"),
    CHECKOUT_COMPLETED("checkout_completed"),
    COUPON_APPLIED("coupon_applied"),

    /** Do not send this for an order passed to [Mixa.trackOrder]; the server already records it. */
    PURCHASE("purchase"),
    REFUND("refund"),
    BUTTON_CLICK("button_click"),
    SEARCH("search"),
    AFFILIATE_CLICK("affiliate_click"),
    CREATOR_LINK_CLICK("creator_link_click"),
}
