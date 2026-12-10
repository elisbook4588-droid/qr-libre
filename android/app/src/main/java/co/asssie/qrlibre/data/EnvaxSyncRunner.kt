package co.asssie.qrlibre.data

import android.content.Context
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.net.URI

internal class EnvaxSyncConfigStore(context: Context) {
    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun load(): Config? {
        val baseUrl = prefs.getString(KEY_BASE_URL, null)?.trim().orEmpty()
        val anonKey = prefs.getString(KEY_ANON_KEY, null)?.trim().orEmpty()
        if (!validEnvaxEndpoint(baseUrl) || anonKey.isEmpty()) return null
        return Config(baseUrl, anonKey)
    }

    fun save(baseUrl: String, anonKey: String): Boolean {
        val normalized = baseUrl.trim().trimEnd('/')
        if (!validEnvaxEndpoint(normalized) || anonKey.isBlank()) return false
        val existing = load()
        if (existing != null && existing != Config(normalized, anonKey.trim())) return false
        return prefs.edit().putString(KEY_BASE_URL, normalized).putString(KEY_ANON_KEY, anonKey.trim()).commit()
    }

    data class Config(val baseUrl: String, val anonKey: String)

    private companion object {
        const val PREFS = "envax_sync_config"
        const val KEY_BASE_URL = "base_url"
        const val KEY_ANON_KEY = "anon_key"
    }
}

internal fun validEnvaxEndpoint(url: String): Boolean = runCatching {
    val uri = URI(url)
    uri.scheme == "https" && !uri.host.isNullOrBlank() &&
        uri.userInfo == null && uri.query == null && uri.fragment == null &&
        (uri.path.isNullOrEmpty() || uri.path == "/")
}.getOrDefault(false)

/** Retry while the listener/process is alive; every rebind restarts the drain. */
internal object EnvaxSyncRunner {
    private val executor = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "envax-sync").apply { isDaemon = true }
    }
    private val started = AtomicBoolean(false)
    private val queued = AtomicBoolean(false)

    fun start(context: Context) {
        val appContext = context.applicationContext
        if (started.compareAndSet(false, true)) {
            executor.scheduleWithFixedDelay({ runCatching { drain(appContext) } }, 0, 15, TimeUnit.SECONDS)
        }
    }
    fun submit(context: Context) {
        val appContext = context.applicationContext
        start(appContext)
        if (!queued.compareAndSet(false, true)) return
        executor.execute {
            try { runCatching { drain(appContext) } }
            finally { queued.set(false) }
        }
    }
    private fun drain(context: Context) {
        val credentials = EnvaxDeviceStore(context).load() ?: return
        val config = EnvaxSyncConfigStore(context).load() ?: return
        EnvaxSyncCoordinator(
            CapturesDb.get(context),
            EnvaxSyncClient(config.baseUrl, config.anonKey),
        ).sync(credentials)
    }
}
