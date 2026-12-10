package co.asssie.qrlibre.data

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper

class CapturesDb private constructor(context: Context) :
    SQLiteOpenHelper(context, DB_NAME, null, DB_VERSION) {

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE captures(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                `package` TEXT NOT NULL,
                app TEXT NOT NULL,
                title TEXT NOT NULL,
                body TEXT NOT NULL,
                epoch_ms INTEGER NOT NULL,
                verdict TEXT
            )
            """.trimIndent(),
        )
        createOutboxTable(db)
        db.execSQL("CREATE INDEX idx_captures_epoch_ms ON captures(epoch_ms DESC)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // Version 2 adds the owner's classification. Existing rows keep their
        // data and get a null verdict; the table is never dropped.
        if (oldVersion < 2) {
            db.execSQL("ALTER TABLE captures ADD COLUMN verdict TEXT")
        }
        if (oldVersion < 3) {
            createOutboxTable(db)
        }
    }

    private fun createOutboxTable(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS notification_outbox(
                capture_id INTEGER PRIMARY KEY,
                provider TEXT NOT NULL,
                source_package TEXT NOT NULL,
                direction TEXT NOT NULL,
                amount_minor INTEGER,
                currency TEXT,
                reference TEXT,
                observed_at INTEGER NOT NULL,
                fingerprint TEXT NOT NULL UNIQUE,
                idempotency_key TEXT NOT NULL UNIQUE,
                state TEXT NOT NULL DEFAULT 'pending',
                attempts INTEGER NOT NULL DEFAULT 0,
                last_error TEXT,
                next_attempt_at INTEGER,
                FOREIGN KEY(capture_id) REFERENCES captures(id) ON DELETE CASCADE
            )
            """.trimIndent(),
        )
        db.execSQL("CREATE INDEX IF NOT EXISTS idx_notification_outbox_pending ON notification_outbox(state, next_attempt_at, observed_at)")
    }

    /** Returns the new row id, or -1 when the insert failed. */
    fun insertCapture(
        packageName: String,
        app: String,
        title: String,
        body: String,
        epochMs: Long,
    ): Long {
        val values = ContentValues().apply {
            put("`package`", packageName)
            put("app", app)
            put("title", title)
            put("body", body)
            put("epoch_ms", epochMs)
        }
        return writableDatabase.insert("captures", null, values)
    }

    /** Queues parsed facts for authenticated sync; raw notification text never enters this table. */
    fun enqueueObservation(captureId: Long, observation: NotificationObservation): Boolean {
        val values = ContentValues().apply {
            put("capture_id", captureId)
            put("provider", observation.provider)
            put("source_package", observation.sourcePackage)
            put("direction", observation.direction)
            observation.amountMinor?.let { put("amount_minor", it) } ?: putNull("amount_minor")
            observation.currency?.let { put("currency", it) } ?: putNull("currency")
            observation.reference?.let { put("reference", it) } ?: putNull("reference")
            put("observed_at", observation.observedAtEpochMs)
            put("fingerprint", observation.fingerprint)
            put("idempotency_key", observation.idempotencyKey)
        }
        return writableDatabase.insertWithOnConflict(
            "notification_outbox",
            null,
            values,
            SQLiteDatabase.CONFLICT_IGNORE,
        ) != -1L
    }

    /** Quarantine pre-enrollment rows; keep the local notification history intact. */
    fun quarantineUnboundObservations() {
        writableDatabase.execSQL("UPDATE notification_outbox SET state='rejected', last_error='pre_enrollment', next_attempt_at=NULL WHERE state IN ('pending','retry')")
    }

    fun pendingNotificationObservations(limit: Int = 25): List<PendingNotificationObservation> {
        val result = mutableListOf<PendingNotificationObservation>()
        readableDatabase.query(
            "notification_outbox",
            OUTBOX_COLUMNS,
            "state IN ('pending', 'retry') AND (next_attempt_at IS NULL OR next_attempt_at <= ?)",
            arrayOf(System.currentTimeMillis().toString()),
            null,
            null,
            "observed_at ASC, capture_id ASC",
            limit.coerceIn(1, 100).toString(),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                result += cursor.toPendingObservation()
            }
        }
        return result
    }

    fun markObservationSynced(captureId: Long) {
        writableDatabase.update(
            "notification_outbox",
            ContentValues().apply {
                put("state", "synced")
                putNull("last_error")
                putNull("next_attempt_at")
            },
            "capture_id = ?",
            arrayOf(captureId.toString()),
        )
    }

    fun markObservationRetry(captureId: Long, error: String?) {
        writableDatabase.execSQL(
            "UPDATE notification_outbox SET state='retry', attempts=attempts+1, last_error=?, next_attempt_at=? WHERE capture_id=?",
            arrayOf(error?.take(240), System.currentTimeMillis() + RETRY_DELAY_MS, captureId),
        )
    }

    fun markObservationRejected(captureId: Long, error: String?) {
        writableDatabase.update(
            "notification_outbox",
            ContentValues().apply {
                put("state", "rejected")
                put("last_error", error?.take(240))
                putNull("next_attempt_at")
            },
            "capture_id = ?",
            arrayOf(captureId.toString()),
        )
    }

    /**
     * True when an identical capture was stored within [windowMs] of
     * [epochMs]. The listener gets `onNotificationPosted` more than once for a
     * single post; this guard keeps the second callback from inserting a row.
     */
    fun hasRecentDuplicate(
        packageName: String,
        title: String,
        body: String,
        epochMs: Long,
        windowMs: Long = 3_000,
    ): Boolean = readableDatabase.rawQuery(
        "SELECT 1 FROM captures " +
            "WHERE `package` = ? AND title = ? AND body = ? " +
            "AND epoch_ms BETWEEN ? AND ? LIMIT 1",
        arrayOf(
            packageName,
            title,
            body,
            (epochMs - windowMs).toString(),
            (epochMs + windowMs).toString(),
        ),
    ).use { cursor -> cursor.moveToFirst() }

    /** Newest first. The history screen keeps a bounded list. */
    fun recentCaptures(limit: Int = DEFAULT_LIMIT): List<Capture> {
        val captures = mutableListOf<Capture>()
        readableDatabase.query(
            "captures",
            CAPTURE_COLUMNS,
            null,
            null,
            null,
            null,
            "epoch_ms DESC, id DESC",
            limit.toString(),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                captures += cursor.toCapture()
            }
        }
        return captures
    }

    /**
     * Every row in [startMsInclusive, endMsExclusive), newest first, without
     * the display limit. The history counts today's visible notices from these
     * rows, so a truncated list can never shrink the counter.
     */
    fun capturesBetween(startMsInclusive: Long, endMsExclusive: Long): List<Capture> {
        val captures = mutableListOf<Capture>()
        readableDatabase.query(
            "captures",
            CAPTURE_COLUMNS,
            "epoch_ms >= ? AND epoch_ms < ?",
            arrayOf(startMsInclusive.toString(), endMsExclusive.toString()),
            null,
            null,
            "epoch_ms DESC, id DESC",
        ).use { cursor ->
            while (cursor.moveToNext()) {
                captures += cursor.toCapture()
            }
        }
        return captures
    }

    /** Stores the owner's classification, or clears it when [verdict] is null. */
    fun setVerdict(id: Long, verdict: Verdict?) {
        val values = ContentValues().apply {
            if (verdict == null) putNull("verdict") else put("verdict", verdict.wire)
        }
        writableDatabase.update("captures", values, "id = ?", arrayOf(id.toString()))
    }

    /** True when an identical capture is already stored, with no time window. */
    fun hasExact(packageName: String, title: String, body: String, epochMs: Long): Boolean =
        readableDatabase.rawQuery(
            "SELECT 1 FROM captures WHERE `package` = ? AND title = ? AND body = ? AND epoch_ms = ? LIMIT 1",
            arrayOf(packageName, title, body, epochMs.toString()),
        ).use { cursor -> cursor.moveToFirst() }

    /**
     * Merges a parsed backup into the table. Identical rows already present are
     * skipped, never overwritten; the verdict travels with the row.
     */
    fun importCaptures(captures: List<Capture>): ImportSummary {
        var imported = 0
        var skipped = 0
        val db = writableDatabase
        db.beginTransaction()
        try {
            for (capture in captures) {
                if (hasExact(capture.packageName, capture.title, capture.body, capture.epochMs)) {
                    skipped++
                    continue
                }
                val id = insertCapture(
                    capture.packageName,
                    capture.app,
                    capture.title,
                    capture.body,
                    capture.epochMs,
                )
                if (id < 0) {
                    skipped++
                } else {
                    imported++
                    capture.verdict?.let { setVerdict(id, it) }
                }
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        return ImportSummary(imported, skipped, 0)
    }

    fun clear() {
        writableDatabase.delete("captures", null, null)
    }

    companion object {
        private const val DB_NAME = "qr_libre.db"
        private const val DB_VERSION = 3
        private const val DEFAULT_LIMIT = 500

        private val CAPTURE_COLUMNS = arrayOf(
            "id",
            "`package`",
            "app",
            "title",
            "body",
            "epoch_ms",
            "verdict",
        )
        private val OUTBOX_COLUMNS = arrayOf(
            "capture_id",
            "provider",
            "source_package",
            "direction",
            "amount_minor",
            "currency",
            "reference",
            "observed_at",
            "fingerprint",
            "idempotency_key",
        )
        private const val RETRY_DELAY_MS = 30_000L

        @Volatile
        private var instance: CapturesDb? = null

        fun get(context: Context): CapturesDb =
            instance ?: synchronized(this) {
                instance ?: CapturesDb(context.applicationContext).also { instance = it }
            }
    }
}

data class PendingNotificationObservation(
    val captureId: Long,
    val provider: String,
    val sourcePackage: String,
    val direction: String,
    val amountMinor: Long?,
    val currency: String?,
    val reference: String?,
    val observedAtEpochMs: Long,
    val fingerprint: String,
    val idempotencyKey: String,
)

/** Maps one row selected with the capture columns to its [Capture]. */
private fun Cursor.toCapture(): Capture = Capture(
    id = getLong(0),
    packageName = getString(1),
    app = getString(2),
    title = getString(3),
    body = getString(4),
    epochMs = getLong(5),
    verdict = if (isNull(6)) null else Verdict.fromWire(getString(6)),
)

private fun Cursor.toPendingObservation(): PendingNotificationObservation = PendingNotificationObservation(
    captureId = getLong(0),
    provider = getString(1),
    sourcePackage = getString(2),
    direction = getString(3),
    amountMinor = if (isNull(4)) null else getLong(4),
    currency = if (isNull(5)) null else getString(5),
    reference = if (isNull(6)) null else getString(6),
    observedAtEpochMs = getLong(7),
    fingerprint = getString(8),
    idempotencyKey = getString(9),
)
