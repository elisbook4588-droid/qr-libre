package co.asssie.qrlibre.speaker

import android.content.Context

internal class VoicePreferences(context: Context) {
    private val prefs = context.getSharedPreferences("envax_voice", Context.MODE_PRIVATE)
    var count: Int
        get() = prefs.getInt("count", 3).coerceIn(1, 5)
        set(value) { prefs.edit().putInt("count", value.coerceIn(1, 5)).apply() }
    var seconds: Int
        get() = prefs.getInt("seconds", 5).coerceIn(3, 30)
        set(value) { prefs.edit().putInt("seconds", value.coerceIn(3, 30)).apply() }
}
