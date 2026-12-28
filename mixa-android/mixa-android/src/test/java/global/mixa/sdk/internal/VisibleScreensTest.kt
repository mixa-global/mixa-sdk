package global.mixa.sdk.internal

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VisibleScreensTest {
    private val screens = VisibleScreens<Any>()
    private val first = Any()
    private val second = Any()

    @Test
    fun movingBetweenScreensKeepsTheAppVisible() {
        assertTrue(screens.show(first))
        assertFalse(screens.show(first))
        assertFalse(screens.show(second))
        assertFalse(screens.hide(first))
        assertTrue(screens.hide(second))
    }

    /** The SDK was started while the first screen was already open. */
    @Test
    fun closingAnUnknownScreenDoesNotCloseTheApp() {
        assertTrue(screens.show(second))
        assertFalse(screens.hide(first))
        assertTrue(screens.hide(second))
    }
}
