package co.asssie.qrlibre.speaker

import android.os.SystemClock
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/** All scheduler operations run on the main dispatcher; TTS callbacks only complete deferreds. */
internal class VoiceWorker(
    private val scope: CoroutineScope,
    private val engine: () -> TextToSpeech?,
    private val ready: () -> Boolean,
    private val settings: VoicePreferences,
    private val cue: suspend () -> Unit,
) {
    private val plan = RepeatPlan()
    private val signal = Channel<Unit>(Channel.CONFLATED)
    private val callbacks = ConcurrentHashMap<String, CompletableDeferred<Boolean>>()
    private var job: Job? = null
    private fun now() = SystemClock.elapsedRealtime()
    fun attach(tts: TextToSpeech) {
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String) { Log.d("EnvaxVoice", "voice started") }
            override fun onDone(utteranceId: String) { callbacks[utteranceId]?.complete(true) }
            @Deprecated("Deprecated in Android")
            override fun onError(utteranceId: String) { callbacks[utteranceId]?.complete(false) }
            override fun onError(utteranceId: String, errorCode: Int) { callbacks[utteranceId]?.complete(false) }
            override fun onStop(utteranceId: String, interrupted: Boolean) { callbacks[utteranceId]?.complete(false) }
        })
    }
    fun start() {
        if (job?.isActive == true) return
        job = scope.launch {
            while (isActive) {
                val item = plan.take(now())
                if (item == null) {
                    val wait = plan.waitMs(now())
                    if (wait == null) signal.receive() else withTimeoutOrNull(wait.coerceAtLeast(1)) { signal.receive() }
                    continue
                }
                val success = play(item)
                plan.finished(item, now(), success)
            }
        }
    }
    fun offer(id: Long, text: String, useCue: Boolean) {
        plan.add(id, text, useCue, settings.count, settings.seconds * 1000L, now())
        signal.trySend(Unit)
    }
    fun silenceRepeats() { plan.silenceRepeats(); signal.trySend(Unit) }
    fun reset() {
        job?.cancel(); job=null
        plan.clear()
        engine()?.stop()
        callbacks.clear()
        start()
    }
    fun close() { job?.cancel(); job=null; plan.clear(); callbacks.clear(); signal.close() }
    private suspend fun play(item: RepeatPlan.Item): Boolean {
        val available = withTimeoutOrNull(10000L) { while (!ready() || engine()==null) delay(50); true } ?: false
        if (!available) { Log.w("EnvaxVoice", "voice not ready; notice remains in history"); return false }
        if (item.cue) cue()
        val tts = engine() ?: return false
        val token = UUID.randomUUID().toString()
        val result = CompletableDeferred<Boolean>()
        callbacks[token] = result
        return try {
            if (tts.speak(item.text, TextToSpeech.QUEUE_ADD, null, token) != TextToSpeech.SUCCESS) false
            else withTimeoutOrNull(20000L) { result.await() } ?: run { tts.stop(); false }
        } catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (_: Exception) { false }
        finally { callbacks.remove(token) }
    }
}
