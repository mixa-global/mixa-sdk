# Mixa SDK for Android and iOS

See which creator brought each app visit and order.

When a shopper taps a creator's link and your app opens, the SDK keeps the Mixa click ID from that link. It adds the ID to the events you track, and your server adds it to the order.

```
Creator link  →  Your app  →  Your server  →  Mixa
              (keeps click ID)  (order is paid)  (credits the creator)
```

- **Light:** no other SDKs are added to your app, and network work runs in the background.
- **Works offline:** events are kept on the phone and sent later, for up to 7 days.
- **Private:** no advertising ID, and nothing is sent without consent if you ask for it first.

| | Android | iOS |
|---|---|---|
| Minimum | Android 6.0 (API 23), Kotlin 1.8 | iOS 15, Xcode 16 |
| Package | `global.mixa:mixa-android` | `MixaSDK` |

**Contents:** [Before you start](#before-you-start) · [Android](#android) · [iOS](#ios) · [Events](#events) · [Orders](#orders) · [Consent and privacy](#consent-and-privacy) · [Test your setup](#test-your-setup) · [Settings](#settings) · [Versions](#versions)

## Before you start

You need a **brand ID** from Mixa. It is not a secret, so it can be in your app.

To report orders you also need a **webhook secret**. It belongs on your server only. Never put it in an app or a code repository.

## Android

### 1. Install

The package is not on Maven Central yet. Until it is, clone this repository next to your project and add this to `settings.gradle.kts`:

```kotlin
includeBuild("../mixa-sdk/mixa-android")
```

Then add the SDK to `app/build.gradle.kts`:

```kotlin
dependencies {
    implementation("global.mixa:mixa-android:1.0.0")
}
```

### 2. Start

Start the SDK in your `Application` class. If the class is new, register it in the manifest with `android:name=".MyApplication"`.

```kotlin
import android.app.Application
import global.mixa.sdk.Mixa
import global.mixa.sdk.MixaConfig

class MyApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        Mixa.start(this, MixaConfig(brandId = "YOUR_BRAND_ID", shopUrl = "yourstore.com"))
    }
}
```

### 3. Open links in your app

Add this to your launcher activity in `AndroidManifest.xml`, and set `android:launchMode="singleTask"` on it:

```xml
<intent-filter android:autoVerify="true">
    <action android:name="android.intent.action.VIEW" />
    <category android:name="android.intent.category.DEFAULT" />
    <category android:name="android.intent.category.BROWSABLE" />
    <data android:scheme="https" android:host="yourstore.com" />
</intent-filter>
```

The SDK reads a link that launches the app by itself. Pass on links that arrive while the app is open:

```kotlin
override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    setIntent(intent)
    Mixa.handleDeepLink(intent)
    // Then open the right screen
}
```

Your website must confirm that the app is yours, with an [`assetlinks.json`](https://developer.android.com/training/app-links) file.

## iOS

### 1. Install

In Xcode, choose **File > Add Package Dependencies**, enter this address and add `MixaSDK` to your app target:

```
https://github.com/mixa-global/mixa-sdk
```

Or in `Package.swift`:

```swift
.package(url: "https://github.com/mixa-global/mixa-sdk", from: "1.0.0")
```

Until 1.0.0 is released, use the beta: choose **Exact Version** in Xcode and enter `1.0.0-beta.2`, or write `exact: "1.0.0-beta.2"` in `Package.swift`.

### 2. Start, and open links in your app

```swift
import MixaSDK
import SwiftUI

@main
struct MyApp: App {
    init() {
        Mixa.start(MixaConfig(brandId: "YOUR_BRAND_ID", shopUrl: "yourstore.com"))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onOpenURL { url in
                    Mixa.handleDeepLink(url)
                    // Then open the right screen
                }
        }
    }
}
```

<details>
<summary>UIKit</summary>

Call `Mixa.start` in `application(_:didFinishLaunchingWithOptions:)`. Pass each `NSUserActivity` to `Mixa.handleDeepLink`, both in `scene(_:continue:)` and from `connectionOptions.userActivities` in `scene(_:willConnectTo:options:)`.

</details>

### 3. Connect your website

In Xcode, open **Signing & Capabilities**, add **Associated Domains** and enter `applinks:yourstore.com`.

Your website must confirm that the app is yours, with an [`apple-app-site-association`](https://developer.apple.com/documentation/xcode/supporting-associated-domains) file.

## Events

Creator clicks and app opens are tracked for you. Add a line for anything else you want to see in Mixa. The SDK adds the click ID.

```kotlin
// Android
Mixa.screen("Product")
Mixa.track(MixaEvent.PRODUCT_VIEW, mapOf("productId" to "SKU-1", "price" to 1201, "currency" to "AED"))
Mixa.track("size_guide_opened")
```

```swift
// iOS
Mixa.screen("Product")
Mixa.track(.productView, properties: ["productId": "SKU-1", "price": 1201, "currency": "AED"])
Mixa.track("size_guide_opened")
```

| When the shopper… | Android | iOS |
|---|---|---|
| Views a product | `MixaEvent.PRODUCT_VIEW` | `.productView` |
| Views a collection | `MixaEvent.COLLECTION_VIEW` | `.collectionView` |
| Adds to cart | `MixaEvent.ADD_TO_CART` | `.addToCart` |
| Removes from cart | `MixaEvent.REMOVE_FROM_CART` | `.removeFromCart` |
| Applies a coupon | `MixaEvent.COUPON_APPLIED` | `.couponApplied` |
| Starts checkout | `MixaEvent.CHECKOUT_STARTED` | `.checkoutStarted` |
| Searches | `MixaEvent.SEARCH` | `.search` |

For a logged-in customer, call `Mixa.identify("customer_12345")` with your own customer ID. Do not use an email or phone number as the ID.

> **Do not put personal data in event names or properties**, such as an email, phone number or address. They are sent as they are.

## Orders

Your server reports orders, not the app. This way only paid orders count, and nobody can report false ones from a phone.

1. **In the app,** send the click ID to your server with the order. It is empty when no creator sent the shopper.

   ```kotlin
   orderRequest.clickId = Mixa.clickId   // The same in Swift
   ```

2. **On your server,** save it with the order. When the order is paid, report it to the Mixa order webhook with that click ID.

Mixa sends you the webhook guide together with your secret.

## Consent and privacy

Tracking is on by default. To ask the shopper first, start with consent pending:

```kotlin
// Android
MixaConfig(brandId = "YOUR_BRAND_ID", shopUrl = "yourstore.com", consent = MixaConsent.PENDING)
Mixa.setConsent(MixaConsent.GRANTED) // or DENIED
```

```swift
// iOS
MixaConfig(brandId: "YOUR_BRAND_ID", shopUrl: "yourstore.com", consent: .pending)
Mixa.setConsent(.granted) // or .denied
```

Nothing is sent until the shopper agrees, and the answer is remembered. `Mixa.forget()` deletes everything the SDK stored on the phone.

What the SDK sends:

- The link that opened the app, without values such as emails, phone numbers and passwords
- Your events
- A random visitor ID, the phone model, and the system and app versions
- Your customer ID and any traits, if you call `Mixa.identify`. The `email` and `phone` traits are hashed on the phone

Use this list for your privacy policy and the store privacy forms.

## Test your setup

Start with `debug` on to see what the SDK does, in Logcat (tag `Mixa`) or the Xcode console. Then open a link by hand.

Android:

```bash
adb shell am start -a android.intent.action.VIEW -d "'https://yourstore.com/product/123?utm_source=mixa&mixa_clickId=mxTest12345'" com.yourstore.app
```

iOS Simulator, if your app has its own URL scheme:

```bash
xcrun simctl openurl booted "yourapp://product/123?utm_source=mixa&mixa_clickId=mxTest12345"
```

`Mixa.clickId` is now `mxTest12345`.

| Problem | Likely cause |
|---|---|
| "Not started" in the log | `Mixa.start` did not run, or the brand ID is not 24 characters long |
| The link opens the website | The website file is missing or does not match your app. Reinstall the app after fixing it |
| No click ID after a link | The link was not passed to `Mixa.handleDeepLink`, or a redirect removed `mixa_clickId` |
| An "Open in App" button loses the click | The button must pass on the whole query of the page |

## Settings

Options for `MixaConfig`:

| Option | Default | What it does |
|---|---|---|
| `brandId` | | Your Mixa brand ID |
| `shopUrl` | none | Your store's domain, as registered with Mixa |
| `consent` | granted | See [Consent and privacy](#consent-and-privacy) |
| `attributionDays` | 30 | How long a click ID is kept, from 1 to 365 days |
| `affiliateOnly` | false | Send events only for shoppers who came from a creator |
| `testMode` | false | Marks events as test events |
| `debug` | false | Writes what the SDK does to the log |

Other functions:

| Function | What it does |
|---|---|
| `Mixa.decorateUrl(url)`, on iOS `Mixa.decorate(url)` | Adds the click ID to a link to your website |
| `Mixa.attribution` | The click ID, UTM values, visitor and session |
| `Mixa.clearClickId()` | Forgets the current click |

## Versions

Android and iOS share one version number. Updates within `1.x` keep your code working. A new first number, such as `2.0.0`, means you may need to change code. See [CHANGELOG.md](CHANGELOG.md).

## Work on the SDK

```
Package.swift    iOS package
mixa-ios/        iOS code and tests
mixa-android/    Android code and tests
scripts/         Version and release checks
```

Run the tests of both platforms with `scripts/check-release.sh`.

**Found a security problem?** Please tell Mixa privately. Do not open a public issue.
# mixa-sdk
