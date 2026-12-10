package co.asssie.qrlibre

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.IntentCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import co.asssie.qrlibre.crash.CrashReport
import co.asssie.qrlibre.crash.CrashStore
import co.asssie.qrlibre.crash.crashFile
import co.asssie.qrlibre.data.OnboardingStore
import co.asssie.qrlibre.data.PairingStore
import co.asssie.qrlibre.data.decodeQrFromImage
import co.asssie.qrlibre.notifications.ListenerConnection
import co.asssie.qrlibre.data.DeviceTokenStore
import co.asssie.qrlibre.email.EmailWatchSetting
import co.asssie.qrlibre.notifications.NotificationAccess
import co.asssie.qrlibre.speaker.SpeakerService
import co.asssie.qrlibre.ui.BreBShare
import co.asssie.qrlibre.ui.BreBShareOutcome
import co.asssie.qrlibre.ui.QrLibreApp
import co.asssie.qrlibre.ui.breBShareOutcome
import co.asssie.qrlibre.ui.QrLibreTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {

    private var notificationAccess by mutableStateOf(false)
    private var crashReport by mutableStateOf<String?>(null)

    // A share is handed to the shell as the outcome only; the payload stays in
    // the private store and is never logged.
    private var breBShare by mutableStateOf<BreBShare?>(null)
    private var shareSequence = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The app is light only, so both system bars keep dark icons. The scrim
        // matches the page so devices that respect it do not show a mismatched
        // band and the first frame never flashes white-on-white.
        val pageScrim = 0xFFF7F7F7.toInt()
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.light(pageScrim, pageScrim),
            navigationBarStyle = SystemBarStyle.light(pageScrim, pageScrim),
        )
        val crashStore = CrashStore(crashFile(filesDir))
        crashReport = crashStore.read()
        val onboardingStore = OnboardingStore(this)
        setContent {
            QrLibreTheme {
                val listenerConnected by
                    ListenerConnection.connected.collectAsStateWithLifecycle()
                // The speaker link and its voice belong to SpeakerService. The
                // activity only renders the settings surface; the pairing
                // screen reads the service state directly.
                QrLibreApp(
                    notificationAccess = notificationAccess,
                    listenerConnected = listenerConnected,
                    onOpenNotificationSettings = ::openNotificationSettings,
                    breBShare = breBShare,
                    crashReport = crashReport,
                    onReportCrash = { report ->
                        openCrashReport(report)
                        crashStore.clear()
                        crashReport = null
                    },
                    onDismissCrash = {
                        crashStore.clear()
                        crashReport = null
                    },
                    onboardingSeen = onboardingStore.seen(),
                    onOnboardingSeen = onboardingStore::markSeen,
                )
            }
        }
        // A rotation recreates the activity with the same SEND intent. The
        // stored code already survives in preferences, so only a fresh launch
        // imports it.
        if (savedInstanceState == null) handleShare(intent)
    }

    private fun openCrashReport(report: String) {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(CrashReport.issueUrl(report)))
        try {
            startActivity(intent)
        } catch (_: ActivityNotFoundException) {
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShare(intent)
    }

    override fun onStart() {
        super.onStart()
        // The service keeps the speaker link alive across a lock or a
        // backgrounded app. Reconcile on launch so a speaker that was force-
        // stopped or restarted comes back listening; the capture role only
        // stops a leftover service.
        if (!BuildConfig.LITE) {
            SpeakerService.reconcile(this)
        }
        // The email watch is a foreground service, so closing the UI does not
        // stop it. A reinstall, a reboot or an OEM kill can leave it stopped
        // while the preference stays on; asking again on every foregrounding
        // brings it back without a manual toggle.
        if (BuildConfig.LITE &&
            EmailWatchSetting.isEnabled(this) &&
            DeviceTokenStore(this).load() != null
        ) {
            EmailWatchSetting.start(this)
        }
    }

    override fun onResume() {
        super.onResume()
        // The user may have flipped the switch in system settings.
        if (BuildConfig.LITE) {
            notificationAccess = false
        } else {
            notificationAccess = NotificationAccess.isGranted(this)
            // A force-stop or a reboot leaves the listener unbound even while
            // the setting stays on. Asking the system to rebind fixes that.
            NotificationAccess.requestRebind(this)
        }
    }

    /**
     * Handles ACTION_SEND from the share sheet. An image is decoded with ZXing
     * off the main thread; plain text is used as-is. Only a payload that
     * passes the Bre-B shape check is stored, and the QR tab is shown with
     * the result. An image whose QR cannot be read is reported as such and
     * never falls back to the caption text; an unusable text share stores
     * nothing and shows the general inline message.
     */
    private fun handleShare(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND) return
        val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)
        val stream = IntentCompat.getParcelableExtra(
            intent,
            Intent.EXTRA_STREAM,
            Uri::class.java,
        )
        if (stream == null && sharedText.isNullOrBlank()) return

        if (stream == null) {
            publishShare(sharedText, hadImage = false)
            return
        }
        lifecycleScope.launch {
            val decoded = withContext(Dispatchers.IO) {
                decodeQrFromImage(this@MainActivity, stream)
            }
            publishShare(decoded, hadImage = true)
        }
    }

    private fun publishShare(decoded: String?, hadImage: Boolean) {
        val store = PairingStore(this)
        val outcome = when (val classified = breBShareOutcome(decoded, hadImage)) {
            BreBShareOutcome.IMPORTED ->
                if (decoded != null && store.saveBreBCode(decoded)) {
                    classified
                } else {
                    BreBShareOutcome.NOT_BREB
                }
            BreBShareOutcome.NOT_BREB, BreBShareOutcome.IMAGE_UNREADABLE -> classified
        }
        breBShare = BreBShare(id = ++shareSequence, outcome = outcome)
    }

    private fun openNotificationSettings() {
        try {
            startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        } catch (_: ActivityNotFoundException) {
            try {
                startActivity(Intent(Settings.ACTION_SETTINGS))
            } catch (_: ActivityNotFoundException) {
                // No settings activity to open on this device. The permission
                // card still explains what is missing.
            }
        }
    }
}
