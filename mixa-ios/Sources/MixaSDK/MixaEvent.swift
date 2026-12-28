/// Standard commerce events. Use ``Mixa/track(_:properties:)-(String,_)`` for anything else.
public enum MixaEvent: String, Sendable {
    case productView = "product_view"
    case collectionView = "collection_view"
    case addToCart = "add_to_cart"
    case removeFromCart = "remove_from_cart"
    case checkoutStarted = "checkout_started"
    case checkoutCompleted = "checkout_completed"
    case couponApplied = "coupon_applied"
    /// Do not send this for an order passed to `trackOrder`; the server already records it.
    case purchase
    case refund
    case buttonClick = "button_click"
    case search
    case affiliateClick = "affiliate_click"
    case creatorLinkClick = "creator_link_click"
}
