package global.mixa.sdk.internal

import java.util.Collections
import java.util.IdentityHashMap

/**
 * Knows whether any screen is visible. Screens are remembered one by one: if the SDK starts late, a screen
 * it never saw opening can close, and a plain counter would then take the app for closed.
 */
internal class VisibleScreens<T : Any> {
    private val screens: MutableSet<T> = Collections.newSetFromMap(IdentityHashMap())

    /** @return true if the app has just become visible. */
    fun show(screen: T): Boolean {
        val wasEmpty = screens.isEmpty()
        return screens.add(screen) && wasEmpty
    }

    /** @return true if the app is no longer visible. */
    fun hide(screen: T): Boolean = screens.remove(screen) && screens.isEmpty()
}
