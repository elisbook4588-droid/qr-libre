package co.asssie.qrlibre.ui

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import co.asssie.qrlibre.R

/**
 * Tokens taken from the reference app's light surface. Only the palette is
 * borrowed; no brand asset or copy comes from there.
 *
 * The ARGB constants are pure [Long] values so the JUnit contrast test can pin
 * the real palette without a Compose or rendering dependency. Production
 * constructs its [Color] values from this single source.
 */
internal object QrLibreColorValues {
    const val Page = 0xFFF6F8FCL
    const val Card = 0xFFFFFFFFL
    const val Elevated = 0xFFEDF2F8L
    const val Divider = 0xFFDFE7F0L
    const val BrandBlue = 0xFF1550A5L
    const val BrandOnBlue = Card
    // Legacy accent names retained for source compatibility.
    const val Lime = 0xFFDCE9FBL
    const val OnLime = 0xFF16458BL
    const val Green = 0xFF137344L
    const val Warning = 0xFF8A5A00L
    const val Danger = 0xFFC62828L
    const val DangerText = 0xFFC62828L
    const val Text = 0xFF14243AL
    const val Muted = 0xFF53647AL
    const val SwitchOff = 0xFFCBD5E1L

    /**
     * The active daily-total card is no longer lime: it is a white card with a
     * hairline border, so both tokens point at the neutral pair.
     */
    const val LimeSoft = 0xFFEAF2FFL
    const val HeroSurface = Card
    const val HeroInk = Text

    /**
     * Technical text (notification bodies, package names). Lime is an accent,
     * never a body-text colour on the light page, so this is a readable grey
     * with roughly 10:1 over white.
     */
    const val CodeText = 0xFF34465DL
}

internal object QrLibreColors {
    val BrandBlue = Color(QrLibreColorValues.BrandBlue)
    val BrandOnBlue = Color(QrLibreColorValues.BrandOnBlue)
    val Page = Color(QrLibreColorValues.Page)
    val Card = Color(QrLibreColorValues.Card)
    val Elevated = Color(QrLibreColorValues.Elevated)
    val Divider = Color(QrLibreColorValues.Divider)
    val Lime = Color(QrLibreColorValues.Lime)
    val OnLime = Color(QrLibreColorValues.OnLime)
    val Green = Color(QrLibreColorValues.Green)
    val Warning = Color(QrLibreColorValues.Warning)
    val Danger = Color(QrLibreColorValues.Danger)
    val DangerText = Color(QrLibreColorValues.DangerText)
    val Text = Color(QrLibreColorValues.Text)
    val Muted = Color(QrLibreColorValues.Muted)
    val SwitchOff = Color(QrLibreColorValues.SwitchOff)
    val CodeText = Color(QrLibreColorValues.CodeText)
    val LimeSoft = Color(QrLibreColorValues.LimeSoft)
    val HeroSurface = Color(QrLibreColorValues.HeroSurface)
    val HeroInk = Color(QrLibreColorValues.HeroInk)
}

internal val GeistMonoFamily = FontFamily(
    Font(R.font.geist_mono_regular, FontWeight.Normal),
)

private val GeistFamily = FontFamily(
    Font(R.font.geist_regular, FontWeight.Normal),
    Font(R.font.geist_medium, FontWeight.Medium),
    Font(R.font.geist_bold, FontWeight.Bold),
)

internal val QrLibreLightColors = lightColorScheme(
    primary = QrLibreColors.BrandBlue,
    onPrimary = QrLibreColors.BrandOnBlue,
    primaryContainer = QrLibreColors.Lime,
    onPrimaryContainer = QrLibreColors.OnLime,
    inversePrimary = QrLibreColors.Lime,
    secondary = QrLibreColors.Green,
    onSecondary = QrLibreColors.Card,
    secondaryContainer = QrLibreColors.Elevated,
    onSecondaryContainer = QrLibreColors.Text,
    tertiary = QrLibreColors.Warning,
    onTertiary = QrLibreColors.Card,
    tertiaryContainer = QrLibreColors.Elevated,
    onTertiaryContainer = QrLibreColors.Warning,
    background = QrLibreColors.Page,
    onBackground = QrLibreColors.Text,
    surface = QrLibreColors.Card,
    onSurface = QrLibreColors.Text,
    surfaceVariant = QrLibreColors.Elevated,
    onSurfaceVariant = QrLibreColors.Muted,
    surfaceTint = QrLibreColors.Card,
    surfaceBright = QrLibreColors.Card,
    surfaceDim = QrLibreColors.Page,
    surfaceContainerLowest = QrLibreColors.Card,
    surfaceContainerLow = QrLibreColors.Card,
    surfaceContainer = QrLibreColors.Card,
    surfaceContainerHigh = QrLibreColors.Page,
    surfaceContainerHighest = QrLibreColors.Divider,
    inverseSurface = QrLibreColors.Text,
    inverseOnSurface = QrLibreColors.Card,
    error = QrLibreColors.Danger,
    onError = QrLibreColors.Card,
    errorContainer = Color(0xFFFCEEEE),
    onErrorContainer = QrLibreColors.DangerText,
    outline = QrLibreColors.SwitchOff,
    outlineVariant = QrLibreColors.Divider,
    scrim = Color.Black,
)

private val QrLibreTypography = Typography(
    displayLarge = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Bold,
        fontSize = 56.sp,
        lineHeight = 58.sp,
        letterSpacing = (-2).sp,
        fontFeatureSettings = "tnum",
    ),
    displayMedium = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Bold,
        fontSize = 45.sp,
        lineHeight = 48.sp,
        letterSpacing = (-1.5).sp,
        fontFeatureSettings = "tnum",
    ),
    displaySmall = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Bold,
        fontSize = 36.sp,
        lineHeight = 40.sp,
        letterSpacing = (-1).sp,
        fontFeatureSettings = "tnum",
    ),
    headlineLarge = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Bold,
        fontSize = 32.sp,
        lineHeight = 38.sp,
        letterSpacing = (-0.8).sp,
    ),
    headlineMedium = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Bold,
        fontSize = 28.sp,
        lineHeight = 34.sp,
        letterSpacing = (-0.6).sp,
    ),
    headlineSmall = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Bold,
        fontSize = 24.sp,
        lineHeight = 30.sp,
        letterSpacing = (-0.4).sp,
    ),
    titleLarge = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Bold,
        fontSize = 22.sp,
        lineHeight = 28.sp,
        letterSpacing = (-0.3).sp,
    ),
    titleMedium = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Medium,
        fontSize = 17.sp,
        lineHeight = 24.sp,
        letterSpacing = (-0.1).sp,
    ),
    titleSmall = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Medium,
        fontSize = 15.sp,
        lineHeight = 20.sp,
        letterSpacing = 0.sp,
    ),
    bodyLarge = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Normal,
        fontSize = 16.sp,
        lineHeight = 24.sp,
        letterSpacing = 0.sp,
    ),
    bodyMedium = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 21.sp,
        letterSpacing = 0.1.sp,
    ),
    bodySmall = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Normal,
        fontSize = 13.sp,
        lineHeight = 19.sp,
        letterSpacing = 0.1.sp,
    ),
    labelLarge = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Medium,
        fontSize = 15.sp,
        lineHeight = 20.sp,
        letterSpacing = 0.1.sp,
    ),
    labelMedium = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        letterSpacing = 0.4.sp,
    ),
    labelSmall = TextStyle(
        fontFamily = GeistFamily,
        fontWeight = FontWeight.Medium,
        fontSize = 11.sp,
        lineHeight = 14.sp,
        letterSpacing = 1.2.sp,
    ),
)

private val QrLibreShapes = Shapes(
    extraSmall = RoundedCornerShape(12.dp),
    small = RoundedCornerShape(percent = 50),
    medium = RoundedCornerShape(20.dp),
    large = RoundedCornerShape(24.dp),
    extraLarge = RoundedCornerShape(32.dp),
)

/** Technical text: capture bodies, package names and other machine output. */
internal val MonoBody = TextStyle(
    fontFamily = GeistMonoFamily,
    fontWeight = FontWeight.Normal,
    fontSize = 13.sp,
    lineHeight = 18.sp,
    letterSpacing = 0.sp,
)

@Composable
fun QrLibreTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = QrLibreLightColors,
        typography = QrLibreTypography,
        shapes = QrLibreShapes,
        content = content,
    )
}
