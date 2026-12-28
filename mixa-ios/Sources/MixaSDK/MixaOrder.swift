public struct MixaOrder: Sendable {
    /// Your order number, at most 64 characters. Sent only once per number.
    public var orderNumber: String
    /// Order total, greater than 0.
    public var orderValue: Double
    /// ISO 4217 code such as `AED`.
    public var currency: String
    /// Creator coupon used on the order, if any.
    public var couponCode: String?
    public var items: [Item]

    public init(
        orderNumber: String,
        orderValue: Double,
        currency: String,
        couponCode: String? = nil,
        items: [Item] = []
    ) {
        self.orderNumber = orderNumber
        self.orderValue = orderValue
        self.currency = currency
        self.couponCode = couponCode
        self.items = items
    }

    public struct Item: Sendable {
        public var title: String
        public var price: Double
        public var quantity: Int
        public var productId: String?
        public var sku: String?
        public var variantId: String?
        public var vendor: String?

        public init(
            title: String,
            price: Double,
            quantity: Int = 1,
            productId: String? = nil,
            sku: String? = nil,
            variantId: String? = nil,
            vendor: String? = nil
        ) {
            self.title = title
            self.price = price
            self.quantity = quantity
            self.productId = productId
            self.sku = sku
            self.variantId = variantId
            self.vendor = vendor
        }
    }
}

public struct MixaOrderResult: Sendable, Equatable {
    /// Mixa has received the order.
    public let accepted: Bool
    /// The order is saved on the device and will be retried automatically.
    public let queued: Bool
    /// This order number was already tracked on this device.
    public let deduplicated: Bool
    public let message: String?

    init(accepted: Bool, queued: Bool = false, deduplicated: Bool = false, message: String? = nil) {
        self.accepted = accepted
        self.queued = queued
        self.deduplicated = deduplicated
        self.message = message
    }
}
