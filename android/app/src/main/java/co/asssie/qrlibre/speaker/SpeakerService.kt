package co.asssie.qrlibre.speaker

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.IBinder
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.speech.tts.TextToSpeech
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import co.asssie.qrlibre.MainActivity
import co.asssie.qrlibre.R
import co.asssie.qrlibre.bluetooth.CaptureReceiver
import co.asssie.qrlibre.data.DeviceRole
import co.asssie.qrlibre.data.PairingStore
import co.asssie.qrlibre.data.SpeechStrings
import co.asssie.qrlibre.notifications.ListenerConnection
import co.asssie.qrlibre.notifications.NotificationAccess
import co.asssie.qrlibre.notifications.REBIND_WATCHDOG_INTERVAL_MS
import co.asssie.qrlibre.notifications.shouldWatchdogRebind
import co.asssie.qrlibre.pairing.CaptureFrame
import co.asssie.qrlibre.pairing.CaptureMessage
import co.asssie.qrlibre.pairing.SpeakerConnection
import co.asssie.qrlibre.pairing.SpeakerUiState
import co.asssie.qrlibre.pairing.localAnnouncement
import co.asssie.qrlibre.pairing.speakerAnnouncement
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Keeps the voice alive while the app is closed or the screen is off.
 *
 * The service is the single owner of the GATT connection, of the local
 * announcer and of the voice. It runs in one of two mutually exclusive modes,
 * decided from the store: a paired speaker listens for the capture phone, and
 * an unpaired capture phone with local announcing on reads its own stored
 * notices. In local mode it never touches [CaptureReceiver], so no GATT client
 * is created. The activity only reads its [state].
 *
 * It is started and stopped only through [reconcile], never directly. A
 * [START_STICKY] restart re-reads the store, so a phone that was unpaired or
 * switched role while the process was dead does not come back in a stale mode.
 *
 * The emitter side, `CaptureBroadcaster`, is not owned by this service. The
 * broadcaster lives in the process and is reconciled by the notification
 * listener, so stopping the voice (for example, because a display is bonded)
 * leaves it advertising and serving the GATT characteristic the display
 * depends on.
 *
 * The fixed notification is deliberately quiet: low importance, ongoing and
 * silent. Denying POST_NOTIFICATIONS hides it but does not stop the service,
 * because the audio is the product and the notification is only the visible
 * handle on it.
 */
class SpeakerService : Service() {

    private val store by lazy { PairingStore(this) }
    private val receiver by lazy { CaptureReceiver.get(this) }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private var tts: TextToSpeech? = null
    @Volatile private var voiceReady = false
    private val voice by lazy {
        VoiceWorker(scope, { tts }, { voiceReady }, VoicePreferences(this)) {
            playCue()
            try { delay(LocalCue.SPEECH_DELAY_MS) } finally { releaseTone() }
        }
    }

    /** The last message announced, so a replayed state does not speak twice. */
    private var spokenKey: String? = null

    /** True once [startForeground] accepted the notification. */
    private var inForeground = false

    private var speakerMode = false
    private var localMode = false
    private var speakerJob: Job? = null
    private var localJob: Job? = null

    /** Asks the system to bind the listener while local mode needs it. */
    private var watchdogJob: Job? = null

    /** The delayed voice and the tone cleanup for the current local cue. */
    private var cueJob: Job? = null

    /** The tone player of the current cue, released as soon as it is over. */
    private var tone: ToneGenerator? = null

    /** Re-applies the mode when the store changes outside an explicit call. */
    private val storeListener =
        SharedPreferences.OnSharedPreferenceChangeListener { _, _ -> onStoreChanged() }

    override fun onCreate() {
        super.onCreate()
        createChannel()
        voice.start()
        initTextToSpeech()
        store.observe(storeListener)
        applyModes()
    }

    /**
     * A per-app language change hands the service a new configuration while it
     * keeps running. Re-apply the voice language and repaint the fixed
     * notification so both follow the language already shown on screen.
     */
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        tts?.let { applyVoiceLanguage(it) }
        updateNotification()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "co.asssie.qrlibre.SILENCE_REPEATS") voice.silenceRepeats()
        // A role change or a settings toggle can arrive while the service is
        // already running, so the mode is re-read before deciding to stay.
        applyModes()
        val role = store.role()
        val peer = store.peer()
        val displayBonded = store.displayAddress() != null
        if (!shouldRunVoiceService(role, peer, store.announceLocal(), displayBonded)) {
            stopSelf()
            return START_NOT_STICKY
        }

        val strings = notificationStrings()
        val text = notificationText(strings)
        val type = if (speakerMode) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        } else {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        }
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, buildNotification(text, strings), type)
            inForeground = true
        } catch (error: Exception) {
            // Missing prerequisite permission or a refused foreground start:
            // leave the phone quiet rather than crash it.
            Log.d(TAG, "foreground start refused: ${error.javaClass.simpleName}")
            stopSelf()
            return START_NOT_STICKY
        }

        if (speakerMode) receiver.start()
        return START_STICKY
    }

    override fun onDestroy() {
        store.stopObserving(storeListener)
        LocalAnnouncer.deactivate()
        voice.close()
        scope.cancel()
        speakerJob = null
        localJob = null
        watchdogJob = null
        stopCue()
        // Only the speaker client stops. CaptureBroadcaster is process-wide
        // and stays up: a bonded display depends on the emitter while the
        // voice is off.
        if (speakerMode) receiver.stop()
        tts?.stop()
        tts?.shutdown()
        tts = null
        speakerMode = false
        localMode = false
        // The collector is gone, so the transition back to idle is published
        // here; the last verified message is kept for the screen.
        _state.update { it.copy(connection = SpeakerConnection.IDLE) }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    /**
     * Handles a pairing change made without reconcile, most importantly the
     * first speaker that connects to the capture phone's GATT server. Once a
     * peer exists the capture phone delegates and must stop speaking its own
     * notices, so the stale local mode cannot double the voice.
     */
    private fun onStoreChanged() {
        applyModes()
        val role = store.role()
        val peer = store.peer()
        val displayBonded = store.displayAddress() != null
        if (!shouldRunVoiceService(role, peer, store.announceLocal(), displayBonded)) {
            stopSelf()
            return
        }
        updateNotification()
    }

    /**
     * Brings the two modes in line with the store without restarting the
     * process. Only one can be on at a time because their role and peer
     * predicates cannot both hold.
     */
    private fun applyModes() {
        val role = store.role()
        val peer = store.peer()
        val wantSpeaker = shouldRunSpeakerService(role, peer)
        val wantLocal = shouldAnnounceLocally(
            role,
            peer,
            store.announceLocal(),
            displayBonded = store.displayAddress() != null,
        )

        if (wantSpeaker != speakerMode || wantLocal != localMode) {
            voice.reset()
            stopCue()
        }
        if (wantSpeaker != speakerMode) {
            speakerMode = wantSpeaker
            speakerJob?.cancel()
            speakerJob = null
            if (wantSpeaker) {
                startSpeakerMode()
            } else {
                receiver.stop()
                _state.update { it.copy(connection = SpeakerConnection.IDLE) }
            }
        }

        if (wantLocal != localMode) {
            localMode = wantLocal
            localJob?.cancel()
            localJob = null
            if (wantLocal) {
                startLocalMode()
            } else {
                LocalAnnouncer.deactivate()
                // Leaving local mode, e.g. because a speaker just paired, must
                // not let a queued cue sound after the delegation.
                stopCue()
                stopRebindWatchdog()
            }
        }
    }

    private fun startSpeakerMode() {
        // The process may already hold a verified message when the service
        // starts. It was shown by the app, not received by this service, so it
        // is never spoken on start; only frames that arrive now are.
        spokenKey = null
        receiver.state.value.lastMessage?.let { spokenKey = keyOf(it) }
        speakerJob = scope.launch {
            receiver.state.collect { speakerState ->
                _state.value = speakerState
                updateNotification()
                val message = speakerState.lastMessage ?: return@collect
                val key = keyOf(message)
                if (key == spokenKey) return@collect
                spokenKey = key
                Log.d(TAG, "verified notice ${message.id} received")
                announceFrame(message)
            }
        }
    }

    private fun startLocalMode() {
        // Same rule as the speaker side: a notice stored before this mode
        // started is not replayed now.
        spokenKey = null
        LocalAnnouncer.activate()
        localJob = scope.launch {
            LocalAnnouncer.notices.collect { notice ->
                val key = keyOf(notice.message)
                if (key == spokenKey) return@collect
                spokenKey = key
                Log.d(TAG, "local notice ${notice.message.id} captured")
                announceLocal(notice)
            }
        }
        startRebindWatchdog()
    }

    /**
     * Asks for one rebind now, then keeps asking every
     * [REBIND_WATCHDOG_INTERVAL_MS] while the local mode needs the listener.
     *
     * MIUI can leave the listener unbound even though the access setting is on,
     * and the single `requestRebind` from the activity is not always enough.
     * The loop belongs to this service and to the shared scope, so it stops
     * with the service; the policy keeps it silent on a speaker phone and once
     * the system delivered the binding. Only the fact is ever logged.
     */
    private fun startRebindWatchdog() {
        if (watchdogJob != null) return
        requestListenerRebind()
        watchdogJob = scope.launch {
            while (isActive) {
                delay(REBIND_WATCHDOG_INTERVAL_MS)
                val needsRebind = shouldWatchdogRebind(
                    accessGranted = NotificationAccess.isGranted(this@SpeakerService),
                    listenerConnected = ListenerConnection.connected.value,
                    role = store.role(),
                )
                if (needsRebind) requestListenerRebind()
            }
        }
    }

    private fun stopRebindWatchdog() {
        watchdogJob?.cancel()
        watchdogJob = null
    }

    private fun requestListenerRebind() {
        // Requested only when the setting grants access; a refusal by the
        // system is still a request, and the next tick tries again later.
        if (NotificationAccess.requestRebind(this)) {
            Log.d(TAG, "listener rebind requested")
        }
    }

    private fun createChannel() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.speaker_channel_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = getString(R.string.speaker_channel_description)
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(
        text: String,
        strings: SpeakerNotificationStrings,
    ): Notification {
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val silence = PendingIntent.getService(this, 1,
            Intent(this, SpeakerService::class.java).setAction("co.asssie.qrlibre.SILENCE_REPEATS"),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .addAction(R.drawable.ic_bell, "Silenciar repeticiones", silence)
            .setSmallIcon(R.drawable.ic_bell)
            .setContentTitle(strings.title)
            .setContentText(text)
            .setContentIntent(open)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setShowWhen(false)
            .build()
    }

    /** Keeps the fixed notification in sync with the link, when it is shown. */
    private fun updateNotification() {
        if (!inForeground) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val strings = notificationStrings()
        try {
            manager.notify(NOTIFICATION_ID, buildNotification(notificationText(strings), strings))
        } catch (_: Exception) {
            // A refused notification update never stops the listening.
        }
    }

    /**
     * The fixed-notification body for the mode this service currently owns.
     *
     * The speaker only names the capture phone once GATT is connected; while
     * scanning it keeps saying it is searching. A capture phone never touches
     * the receiver, so local mode cannot create a GATT client just to paint.
     */
    private fun notificationText(strings: SpeakerNotificationStrings): String {
        val role = store.role()
        val peer = store.peer()
        val name = if (role == DeviceRole.SPEAKER) {
            val connected = speakerMode &&
                receiver.state.value.connection == SpeakerConnection.CONNECTED
            if (connected) peer?.name else null
        } else {
            peer?.name
        }
        return announceNotificationText(role, name, strings)
    }

    /** The notification copy in the app's current language. */
    private fun notificationStrings(): SpeakerNotificationStrings =
        SpeakerNotificationStrings(
            title = getString(R.string.speaker_notification_title),
            connected = getString(R.string.speaker_notification_connected),
            searching = getString(R.string.speaker_notification_searching),
            announcingLocal = getString(R.string.announce_notification_local),
            forwarding = getString(R.string.announce_notification_forward),
        )

    /** The spoken copy in the app's current language. */
    private fun speechStrings(): SpeechStrings =
        SpeechStrings(
            noticeFrom = getString(R.string.speech_notice_from),
            notice = getString(R.string.speech_notice),
            paymentReceived = getString(R.string.speech_payment_received),
            currency = getString(R.string.speech_currency),
        )

    private fun initTextToSpeech() {
        try {
            tts = TextToSpeech(applicationContext) { status ->
                if (status != TextToSpeech.SUCCESS) {
                    Log.d(TAG, "voice unavailable")
                    return@TextToSpeech
                }
                val engine = tts ?: return@TextToSpeech
                applyVoiceLanguage(engine)
                voice.attach(engine)
                voiceReady = true
                Log.d(TAG, "voice ready")
            }
        } catch (_: Exception) {
            tts = null
            Log.d(TAG, "voice unavailable")
        }
    }

    /**
     * Points the engine at the language the app is running in, so English or
     * Chinese notices are not read with a Spanish voice. Colombian Spanish
     * keeps its regional voice when one is installed; the generic locales are
     * the fallbacks.
     */
    private fun applyVoiceLanguage(engine: TextToSpeech) {
        val appLocale = resources.configuration.locales[0]
        val candidates = when (appLocale.language) {
            "es" -> listOf(Locale.forLanguageTag("es-CO"), Locale.forLanguageTag("es"))
            "zh" -> listOf(Locale.SIMPLIFIED_CHINESE, Locale.forLanguageTag("zh"))
            "en" -> listOf(appLocale, Locale.US)
            else -> listOf(appLocale)
        }
        val available = candidates.any { engine.setLanguage(it) >= TextToSpeech.LANG_AVAILABLE }
        if (!available) Log.d(TAG, "voice language unavailable")
    }

    /**
     * Announces one verified Bluetooth frame.
     *
     * The wire carries no notification text, so there is nothing to read even
     * if a sender tried. Only a frame whose capture phone parsed a positive
     * credit amount is spoken, using the payment-only template. The cue is not
     * played here: the capture phone owns that decision in local mode.
     */
    private fun announceFrame(frame: CaptureFrame) {
        val announcement = speakerAnnouncement(frame, speechStrings())
        val text = announcement.text ?: return
        voice.offer(frame.id, text, false)
    }

    /**
     * Announces one stored capture on this phone.
     *
     * Only the exact Nequi Bre-B credit shape earns the cue and the voice; a
     * debit or an unrecognised notice is dropped without a sound even though it
     * is already stored and shown. Pending cue work is dropped first, so
     * back-to-back notices never overlap and a notice never makes two sounds. A
     * cue that fails still leaves the voice on.
     */
    private fun announceLocal(notice: LocalNotice) {
        val announcement = localAnnouncement(notice.packageName, notice.message, speechStrings())
        val text = announcement.text ?: return
        voice.offer(notice.message.id, text, announcement.cue)
    }

    /** Drops a queued sentence, stops the tone and cancels any vibration. */
    private fun stopCue() {
        cueJob?.cancel()
        cueJob = null
        releaseTone()
        cancelVibration()
    }

    /** Starts the vibration and the tone together; each may fail on its own. */
    private fun playCue() {
        vibrate()
        tone = startTone()
    }

    private fun vibrate() {
        try {
            val device = vibrator()
            if (device == null || !device.hasVibrator()) {
                Log.d(TAG, "cue vibration unavailable")
                return
            }
            device.vibrate(VibrationEffect.createWaveform(LocalCue.VIBRATION_MS, -1))
            Log.d(TAG, "cue vibration requested")
        } catch (_: Exception) {
            // No vibrator service, a refused call or a dead actuator: the tone
            // and the voice are still worth having.
            Log.d(TAG, "cue vibration failed")
        }
    }

    private fun cancelVibration() {
        try {
            vibrator()?.cancel()
        } catch (_: Exception) {
            // Cancelling a vibration that never started is not an error.
        }
    }

    private fun vibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            defaultVibrator()
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Vibrator::class.java)
        }

    @RequiresApi(Build.VERSION_CODES.S)
    private fun defaultVibrator(): Vibrator? =
        getSystemService(VibratorManager::class.java)?.defaultVibrator

    /** A null result means "no tone", never a crash; the voice still follows. */
    private fun startTone(): ToneGenerator? =
        try {
            val generator = ToneGenerator(AudioManager.STREAM_MUSIC, LocalCue.VOLUME)
            if (generator.startTone(ToneGenerator.TONE_PROP_ACK, LocalCue.TONE_MS)) {
                Log.d(TAG, "cue tone started")
                generator
            } else {
                generator.release()
                Log.d(TAG, "cue tone failed")
                null
            }
        } catch (_: Exception) {
            // Tone resources are missing on some builds or the track is refused.
            Log.d(TAG, "cue tone failed")
            null
        }

    private fun releaseTone() {
        val generator = tone ?: return
        tone = null
        try {
            generator.stopTone()
            generator.release()
        } catch (_: Exception) {
            // Releasing a generator that is already gone must not crash.
        }
    }

    /**
     * Speaks [text] for the notice identified by [id] through the existing
     * engine.
     *
     * A missing engine stays silent, and the message is still shown. The status
     * log is emitted once per accepted utterance, never the text itself.
     */
    companion object {
        private const val TAG = "QrLibreSpeakerService"
        private const val CHANNEL_ID = "speaker_foreground"
        private const val NOTIFICATION_ID = 0x51
        private const val UTTERANCE_ID = "qr-libre-notice"

        private val _state = MutableStateFlow(SpeakerUiState())

        /**
         * What the pairing screen paints: the connection the service owns and
         * the last verified message. It stays [SpeakerConnection.IDLE] while
         * no service runs.
         */
        val state: StateFlow<SpeakerUiState> = _state.asStateFlow()

        /**
         * Starts or stops the service to match the stored role and peer.
         *
         * Every mutation of the pairing (launch, pair, unpair, role change,
         * permission grant) calls this, so there is exactly one decision point
         * and no caller has to know whether the service is already running.
         * Only call it while the app is in the foreground: an implicit start
         * from the background is restricted on Android 12+.
         */
        fun reconcile(context: Context) {
            val app = context.applicationContext
            val store = PairingStore(app)
            val intent = Intent(app, SpeakerService::class.java)
            val run = shouldRunVoiceService(
                store.role(),
                store.peer(),
                store.announceLocal(),
                store.displayAddress() != null,
            )
            if (run) {
                try {
                    ContextCompat.startForegroundService(app, intent)
                } catch (error: Exception) {
                    Log.d(TAG, "start refused: ${error.javaClass.simpleName}")
                }
            } else {
                try {
                    app.stopService(intent)
                } catch (_: Exception) {
                    // Stopping a service that is not running is a no-op.
                }
            }
        }

        /** Drops the last shown message, e.g. after pairing with another phone. */
        fun forgetLastMessage(context: Context) {
            CaptureReceiver.get(context.applicationContext).forgetLastMessage()
            _state.update { it.copy(lastMessage = null, droppedFrames = 0) }
        }

        private fun keyOf(message: CaptureMessage): String = "${message.id}:${message.epochMs}"

        private fun keyOf(frame: CaptureFrame): String =
            "${frame.id}:${frame.epochMs}:${frame.counter}"
    }
}
