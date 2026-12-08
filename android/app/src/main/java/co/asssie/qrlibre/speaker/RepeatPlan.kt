package co.asssie.qrlibre.speaker

/** Pure scheduling policy. All calls are serialized by the voice service. */
internal class RepeatPlan {
    internal data class Item(val id: Long, val text: String, val cue: Boolean,
        val remaining: Int, val gapMs: Long, val first: Boolean = true,
        val due: Long = 0L, val generation: Long = 0L)
    private val pending = mutableListOf<Item>()
    private var generation = 0L
    fun add(id: Long, text: String, cue: Boolean, count: Int, gapMs: Long, now: Long) {
        pending += Item(id, text, cue, count.coerceIn(1, 5), gapMs.coerceIn(3000, 30000), due=now, generation=generation)
    }
    fun take(now: Long): Item? {
        val first = pending.indexOfFirst { it.first && it.due <= now }
        val index = if (first >= 0) first else pending.indices.filter { pending[it].due <= now }.minByOrNull { pending[it].due } ?: -1
        return if (index < 0) null else pending.removeAt(index)
    }
    fun waitMs(now: Long): Long? = pending.minOfOrNull { (it.due - now).coerceAtLeast(0L) }
    fun finished(item: Item, now: Long, success: Boolean) {
        if (success && item.generation == generation && item.remaining > 1) {
            pending += item.copy(cue=false, first=false, remaining=item.remaining-1, due=now+item.gapMs)
        }
    }
    /** Silences repeats of existing notices, not first announcements or future notices. */
    fun silenceRepeats() {
        generation++
        pending.removeAll { !it.first }
        for (i in pending.indices) pending[i] = pending[i].copy(remaining=1)
    }
    fun clear() { generation++; pending.clear() }
}
