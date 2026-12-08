package co.asssie.qrlibre.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pins the accessibility contract of the real light palette. The ratio math is
 * intentionally test-local: production ships constants, not a contrast engine.
 */
class ContrastTest {

    private val textSurfaces = listOf(
        "Page" to QrLibreColorValues.Page,
        "Card" to QrLibreColorValues.Card,
        "Elevated" to QrLibreColorValues.Elevated,
    )

    @Test
    fun inkAndMutedPassOnPageAndCard() {
        assertContrast(
            label = "ink on page",
            foreground = QrLibreColorValues.Text,
            background = QrLibreColorValues.Page,
        )
        assertContrast(
            label = "ink on card",
            foreground = QrLibreColorValues.Text,
            background = QrLibreColorValues.Card,
        )
        assertContrast(
            label = "muted on page",
            foreground = QrLibreColorValues.Muted,
            background = QrLibreColorValues.Page,
        )
        assertContrast(
            label = "muted on card",
            foreground = QrLibreColorValues.Muted,
            background = QrLibreColorValues.Card,
        )
    }

    @Test
    fun inkOnLimeStaysReadableForTheBadgeAndAccents() {
        assertContrast(
            label = "onLime on lime",
            foreground = QrLibreColorValues.OnLime,
            background = QrLibreColorValues.Lime,
        )
    }

    @Test
    fun accentInkOnTheSoftAccentDoesMeetNormalTextContrast() {
        assertContrast(
            label = "onLime on limeSoft",
            foreground = QrLibreColorValues.OnLime,
            background = QrLibreColorValues.LimeSoft,
        )
    }

    @Test
    fun envaxBrandMeetsContrast() {
        assertContrast("white on ENVAX blue", QrLibreColorValues.BrandOnBlue, QrLibreColorValues.BrandBlue)
        assertContrast("ENVAX blue on white", QrLibreColorValues.BrandBlue, QrLibreColorValues.Card)
        assertContrast("ENVAX blue on soft accent", QrLibreColorValues.BrandBlue, QrLibreColorValues.LimeSoft)
        assertContrast("ENVAX blue on page", QrLibreColorValues.BrandBlue, QrLibreColorValues.Page)
    }

    @Test
    fun errorTextOnFilledErrorSurfaceMeetsNormalTextContrast() {
        assertContrast(
            label = "onError on error",
            foreground = QrLibreLightColors.onError.argbLong(),
            background = QrLibreLightColors.error.argbLong(),
        )
    }

    @Test
    fun errorTextOnErrorContainerMeetsNormalTextContrast() {
        assertContrast(
            label = "onErrorContainer on errorContainer",
            foreground = QrLibreLightColors.onErrorContainer.argbLong(),
            background = QrLibreLightColors.errorContainer.argbLong(),
        )
    }

    @Test
    fun visibleDangerAndSuccessTextMeetNormalTextContrastOnEverySurface() {
        textSurfaces.forEach { (name, surface) ->
            assertContrast(
                label = "DangerText on $name",
                foreground = QrLibreColorValues.DangerText,
                background = surface,
            )
            assertContrast(
                label = "Green on $name",
                foreground = QrLibreColorValues.Green,
                background = surface,
            )
        }
    }

    @Test
    fun baselineBodyMutedAndCodeTextStayReadableOnEverySurface() {
        val foregrounds = listOf(
            "Text" to QrLibreColorValues.Text,
            "Muted" to QrLibreColorValues.Muted,
            "CodeText" to QrLibreColorValues.CodeText,
        )
        foregrounds.forEach { (foregroundName, foreground) ->
            textSurfaces.forEach { (surfaceName, surface) ->
                assertContrast(
                    label = "$foregroundName on $surfaceName",
                    foreground = foreground,
                    background = surface,
                )
            }
        }
    }

    @Test
    fun heroInkStaysReadableOnTheWhiteHeroSurface() {
        assertContrast(
            label = "HeroInk on HeroSurface",
            foreground = QrLibreColorValues.HeroInk,
            background = QrLibreColorValues.HeroSurface,
        )
    }

    @Test
    fun lightTokensMapToTheIntendedPaletteValues() {
        assertEquals(
            "the page is the near-white reference surface",
            QrLibreColorValues.Page,
            QrLibreLightColors.background.argbLong(),
        )
        assertEquals(
            "cards are plain white",
            QrLibreColorValues.Card,
            QrLibreLightColors.surface.argbLong(),
        )
        assertEquals(
            "body ink is the near-black reference colour",
            QrLibreColorValues.Text,
            QrLibreLightColors.onSurface.argbLong(),
        )
        assertEquals(
            "secondary text is the muted grey reference colour",
            QrLibreColorValues.Muted,
            QrLibreLightColors.onSurfaceVariant.argbLong(),
        )
        assertEquals(
            "ENVAX blue is primary",
            QrLibreColorValues.BrandBlue,
            QrLibreLightColors.primary.argbLong(),
        )
        assertEquals(
            "onPrimary is white",
            QrLibreColorValues.BrandOnBlue,
            QrLibreLightColors.onPrimary.argbLong(),
        )
        assertEquals(
            "dividers are the hairline grey",
            QrLibreColorValues.Divider,
            QrLibreLightColors.outlineVariant.argbLong(),
        )
        assertEquals(
            "error is the filled danger surface",
            QrLibreColorValues.Danger,
            QrLibreLightColors.error.argbLong(),
        )
        assertEquals(
            "onError must be white on the filled danger surface",
            QrLibreColorValues.Card,
            QrLibreLightColors.onError.argbLong(),
        )
        assertEquals(
            "onErrorContainer must use the readable danger text token",
            QrLibreColorValues.DangerText,
            QrLibreLightColors.onErrorContainer.argbLong(),
        )
    }

    private fun assertContrast(label: String, foreground: Long, background: Long) {
        val ratio = contrastRatio(foreground, background)
        assertTrue(
            "$label must be at least 4.5:1, was ${"%.2f".format(Locale.US, ratio)}:1",
            ratio >= 4.5,
        )
    }
}

private fun Color.argbLong(): Long = toArgb().toLong() and 0xFFFFFFFFL

/**
 * WCAG 2.1 relative-luminance contrast for opaque sRGB colors.
 * Test-only: the shipping app has no contrast engine.
 */
private fun contrastRatio(foreground: Long, background: Long): Double {
    val first = relativeLuminance(foreground)
    val second = relativeLuminance(background)
    return (max(first, second) + 0.05) / (min(first, second) + 0.05)
}

private fun relativeLuminance(argb: Long): Double {
    fun channel(shift: Int): Double {
        val value = ((argb shr shift) and 0xFF).toDouble() / 255.0
        return if (value <= 0.04045) value / 12.92 else ((value + 0.055) / 1.055).pow(2.4)
    }

    return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
}
