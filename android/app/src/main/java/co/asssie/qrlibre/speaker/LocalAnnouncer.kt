package co.asssie.qrlibre.speaker

import co.asssie.qrlibre.pairing.CaptureMessage
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * A capture this phone stored and will announce itself.
 *
 * [packageName] travels with the message because the payment rule needs the
 * exact source, and the Bluetooth [CaptureMessage] carries only the app label.
 */
data class LocalNotice(val packageName: String, val message: CaptureMessage)

/**
 * The hand-off from the notification listener to the foreground service for
 * notices this phone captures and announces itself.
 *
 * It carries only a row that was already stored, so the listener publishes it
 * after the insert and never on a deduplicated callback. When the service runs
 * in speaker mode it ignores this flow; the two modes are mutually exclusive,
 * which keeps one notice from making two sounds.
 */
object LocalAnnouncer {

    private val _lastNotice = MutableStateFlow<LocalNotice?>(null)

    /** The last stored capture with its package, or null when nothing was published. */
    val lastNotice: StateFlow<LocalNotice?> = _lastNotice.asStateFlow()

    private val queue = Channel<LocalNotice>(Channel.UNLIMITED)
    internal val notices = queue.receiveAsFlow()
    private var active = false
    @Synchronized internal fun activate() { while (queue.tryReceive().isSuccess) {} ; active = true }
    @Synchronized internal fun deactivate() { active = false; while (queue.tryReceive().isSuccess) {} }

    /** Publishes [message]; called only after the row exists in the table. */
    @Synchronized fun publish(packageName: String, message: CaptureMessage) {
        val notice = LocalNotice(packageName, message)
        _lastNotice.value = notice
        if (active) queue.trySend(notice)
    }

    /** Drops the last notice, so a later service start does not replay it. */
    fun forget() {
        _lastNotice.value = null
    }
}
