package co.asssie.qrlibre.data

/** Drains the durable outbox; callers decide when to run it off the main thread. */
internal class EnvaxSyncCoordinator(
    private val db: CapturesDb,
    private val client: EnvaxSyncClient,
) {
    fun sync(credentials: EnvaxDeviceCredentials, limit: Int = 25): Int {
        var completed = 0
        for (pending in db.pendingNotificationObservations(limit)) {
            val observation = NotificationObservation(
                provider = pending.provider,
                sourcePackage = pending.sourcePackage,
                direction = pending.direction,
                amountMinor = pending.amountMinor,
                currency = pending.currency,
                reference = pending.reference,
                observedAtEpochMs = pending.observedAtEpochMs,
                fingerprint = pending.fingerprint,
                idempotencyKey = pending.idempotencyKey,
            )
            // Legacy general notifications remain in local history, not remote finance.
            if (!isRemoteFinancialObservation(observation)) {
                db.markObservationRejected(pending.captureId, "local_only_nonfinancial")
                continue
            }
            when (val result = client.ingest(credentials, observation)) {
                is EnvaxSyncResult.Synced -> {
                    db.markObservationSynced(pending.captureId)
                    completed++
                }
                EnvaxSyncResult.Rejected -> db.markObservationRejected(pending.captureId, "backend_rejected")
                EnvaxSyncResult.Unauthorized -> db.markObservationRetry(pending.captureId, "unauthorized")
                EnvaxSyncResult.Unavailable -> db.markObservationRetry(pending.captureId, "unavailable")
            }
        }
        return completed
    }
}
