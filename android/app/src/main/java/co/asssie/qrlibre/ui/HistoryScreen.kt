package co.asssie.qrlibre.ui

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import co.asssie.qrlibre.R
import co.asssie.qrlibre.data.Capture
import co.asssie.qrlibre.data.CaptureEvents
import co.asssie.qrlibre.data.CapturesDb
import co.asssie.qrlibre.data.DeviceRole
import co.asssie.qrlibre.data.NoticeKind
import co.asssie.qrlibre.data.PairingStore
import co.asssie.qrlibre.data.classifyNotice
import co.asssie.qrlibre.data.localDayRange
import co.asssie.qrlibre.data.millisUntilNextLocalMidnight
import co.asssie.qrlibre.data.parsePaymentNotice
import co.asssie.qrlibre.email.EmailWatchSetting
import co.asssie.qrlibre.notifications.ListenerUiState
import co.asssie.qrlibre.pairing.SpeakerConnection
import co.asssie.qrlibre.pairing.SpeakerUiState
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
internal fun HistoryScreen(
    status: ListenerUiState,
    tab: HistoryTab,
    role: DeviceRole,
    speakerState: SpeakerUiState,
    peerName: String?,
    announcingLocally: Boolean,
    selectedApps: Int,
    emailOnly: Boolean = false,
    onOpenNotificationSettings: () -> Unit,
    onOpenApps: () -> Unit,
    onOpenSettings: () -> Unit,
    onOpenQr: (() -> Unit)? = null,
    onOpenHistory: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val db = remember { CapturesDb.get(context) }
    // The balance mask is a persisted owner choice: the screen paints it and
    // writes it on every tap, so leaving Inicio and coming back keeps it.
    val pairingStore = remember(context) { PairingStore(context) }
    var hideBalance by remember { mutableStateOf(pairingStore.hideBalance()) }
    val version by CaptureEvents.version.collectAsStateWithLifecycle()
    var captures by remember { mutableStateOf<List<Capture>?>(null) }
    // Null means the total is not known yet (or the day read failed); the
    // screen never presents an unread total as a confirmed zero.
    var todayTotal by remember { mutableStateOf<Long?>(null) }
    var todayCount by remember { mutableStateOf<Long?>(null) }
    // Bumped by a local midnight, a resume and a system time/time-zone change.
    var dayTick by remember { mutableStateOf(0) }
    // Read on resume so the panel reflects a toggle done in Settings.
    var emailWatch by remember { mutableStateOf(EmailWatchSetting.isEnabled(context)) }

    LaunchedEffect(version, dayTick) {
        val loaded = withContext(Dispatchers.IO) {
            val rows = db.recentCaptures()
            val range = localDayRange(System.currentTimeMillis())
            val today = try {
                db.capturesBetween(range.startMs, range.endMs)
            } catch (_: Exception) {
                // A failed read is unknown, not an empty day.
                null
            }
            val credits = today?.let { day -> creditNotices(day, ::classifyCapture) }
            val total = credits?.let { creditRows ->
                // A credit whose amount cannot be parsed contributes nothing;
                // it is never replaced by a guessed value.
                todayTotalMinor(
                    creditRows.mapNotNull { capture ->
                        parsePaymentNotice(capture.packageName, capture.title, capture.body)
                            ?.amountMinor
                    },
                )
            }
            LoadedHistory(rows, total, credits?.size?.toLong())
        }
        captures = loaded.recent
        todayTotal = loaded.total
        todayCount = loaded.count
    }

    // In-process midnight refresh while the screen is composed. It restarts
    // after every refresh, so a resume or a clock change recomputes the delay
    // from the current time instead of keeping a mistimed sleep. The one-second
    // guard keeps the timer from firing just before the boundary, and the
    // coroutine is cancelled with the screen.
    LaunchedEffect(dayTick) {
        while (true) {
            delay(millisUntilNextLocalMidnight(System.currentTimeMillis()) + 1_000L)
            dayTick++
        }
    }

    // Coming back from another app or settings may follow a manual clock or
    // time-zone change while the app was backgrounded.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        dayTick++
        emailWatch = EmailWatchSetting.isEnabled(context)
    }

    // System time and time-zone changes are protected broadcasts. The receiver
    // exists only while the screen is composed: registered at runtime,
    // unregistered on dispose, with no manifest entry and no permission.
    DisposableEffect(context) {
        val timeReceiver = object : BroadcastReceiver() {
            override fun onReceive(receiverContext: Context?, intent: Intent?) {
                dayTick++
            }
        }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_TIME_CHANGED)
            addAction(Intent.ACTION_TIMEZONE_CHANGED)
        }
        ContextCompat.registerReceiver(
            context,
            timeReceiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        onDispose {
            context.unregisterReceiver(timeReceiver)
        }
    }

    val scope = rememberCoroutineScope()
    var confirmClear by remember { mutableStateOf(false) }
    val list = captures
    var query by rememberSaveable { mutableStateOf("") }
    var appFilter by rememberSaveable { mutableStateOf("") }
    val filtered = remember(list, query, appFilter) {
        list?.let { rows -> filterCaptures(rows, HistoryFilter(query, appFilter.ifBlank { null })) }
    }
    val apps = remember(list) {
        list?.map { capture -> capture.app }?.distinct()?.sorted().orEmpty()
    }
    // The stored rows stay untouched; the selected tab only decides what this
    // screen paints. Export, the detail view and the clear action still use
    // the full stored table. Only the credit count matters on "Hoy": it tells
    // the hero whether the day has anything to total and the quiet line
    // whether the day is empty.
    val todayCredits = remember(list) {
        list?.let { rows -> visibleTabCaptures(rows, HistoryTab.TODAY, ::classifyCapture) }
    }
    val hero = historyHeroFor(role)
    val presentation = remember(status, todayCredits, hero) {
        resolveHistoryPresentation(
            status = status,
            hasCaptures = !todayCredits.isNullOrEmpty(),
            hero = hero,
            listenerRequired = !emailOnly,
        )
    }
    val listState = rememberLazyListState()
    var openCapture by remember { mutableStateOf<Capture?>(null) }
    // System back closes the detail first; only an already-open list lets the
    // activity handle back and exit. The selected tab is untouched, so back
    // lands on the same half the capture was opened from.
    BackHandler(enabled = openCapture != null) { openCapture = null }
    val opened = openCapture
    if (opened != null) {
        CaptureDetailScreen(
            capture = opened,
            onBack = { openCapture = null },
            onSetVerdict = { verdict ->
                // Show the owner's tap immediately and persist it; the list
                // reloads after the database write notifies.
                openCapture = opened.copy(verdict = verdict)
                scope.launch {
                    withContext(Dispatchers.IO) { db.setVerdict(opened.id, verdict) }
                    CaptureEvents.notifyChanged()
                }
            },
        )
        return
    }

    LazyColumn(
        state = listState,
        modifier = Modifier
            .fillMaxSize()
            .animateContentSize(),
        contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item {
            val settingsLabel = stringResource(R.string.settings_open)
            val home = tab == HistoryTab.TODAY
            val headerInk = if (home) QrLibreColors.BrandOnBlue else MaterialTheme.colorScheme.onSurface
            val headerSecondary = if (home) QrLibreColors.BrandOnBlue else MaterialTheme.colorScheme.onSurfaceVariant
            Row(
                modifier = if (home) Modifier.fillMaxWidth()
                    .clip(MaterialTheme.shapes.large)
                    .background(QrLibreColors.BrandBlue)
                    .padding(horizontal = 16.dp, vertical = 14.dp)
                else Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
            ) {
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        text = if (home) "ENVAX Pay" else stringResource(R.string.history_headline_history),
                        style = MaterialTheme.typography.headlineLarge,
                        color = headerInk,
                    )
                    Text(
                        text = stringResource(R.string.history_note),
                        style = MaterialTheme.typography.bodySmall,
                        color = headerSecondary,
                    )
                    if (tab == HistoryTab.TODAY) {
                        val latest = todayCredits?.maxOfOrNull { it.epochMs }
                        val label = when (val fresh = freshness(latest, System.currentTimeMillis())) {
                            Freshness.None -> stringResource(R.string.history_freshness_none)
                            Freshness.JustNow -> stringResource(R.string.history_freshness_now)
                            is Freshness.Minutes -> pluralStringResource(
                                R.plurals.history_freshness_minutes,
                                fresh.value.toInt(),
                                fresh.value,
                            )
                            is Freshness.Hours -> pluralStringResource(
                                R.plurals.history_freshness_hours,
                                fresh.value.toInt(),
                                fresh.value,
                            )
                            is Freshness.Days -> pluralStringResource(
                                R.plurals.history_freshness_days,
                                fresh.value.toInt(),
                                fresh.value,
                            )
                        }
                        Text(
                            text = label,
                            style = MaterialTheme.typography.bodySmall,
                            color = headerSecondary,
                        )
                    }
                }
                if (tab == HistoryTab.ALL && !list.isNullOrEmpty()) {
                    val clearLabel = stringResource(R.string.history_clear)
                    IconButton(
                        onClick = { confirmClear = true },
                        modifier = Modifier
                            .size(48.dp)
                            .semantics {
                                contentDescription = clearLabel
                            },
                    ) {
                        Icon(
                            painter = painterResource(R.drawable.ic_trash),
                            contentDescription = null,
                            tint = QrLibreColors.DangerText,
                            modifier = Modifier.size(24.dp),
                        )
                    }
                }
                IconButton(
                    onClick = onOpenSettings,
                    modifier = Modifier
                        .size(48.dp)
                        .semantics {
                            contentDescription = settingsLabel
                        },
                ) {
                    Icon(
                        painter = painterResource(R.drawable.ic_settings),
                        contentDescription = null,
                        tint = headerInk,
                        modifier = Modifier.size(24.dp),
                    )
                }
            }
        }

        if (tab == HistoryTab.ALL && !list.isNullOrEmpty()) {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = query,
                        onValueChange = { query = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        placeholder = { Text(stringResource(R.string.history_search_hint)) },
                    )
                    LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        item {
                            FilterChip(
                                selected = appFilter.isBlank(),
                                onClick = { appFilter = "" },
                                label = { Text(stringResource(R.string.history_filter_all)) },
                            )
                        }
                        items(apps, key = { it }) { app ->
                            FilterChip(
                                selected = appFilter == app,
                                onClick = { appFilter = if (appFilter == app) "" else app },
                                label = { Text(app) },
                            )
                        }
                    }
                }
            }
        }

        if (tab == HistoryTab.TODAY) {
            item {
                when (hero) {
                    HistoryHero.SPEAKER -> SpeakerHero(
                        connection = speakerState.connection,
                        peerName = peerName,
                    )

                    HistoryHero.CAPTURE -> HeroCard(
                        status = status,
                        emailOnly = emailOnly,
                        emailWatch = emailWatch,
                        todayTotal = todayTotal,
                        todayCount = todayCount,
                        selectedApps = selectedApps,
                        announcingLocally = announcingLocally,
                        peerName = peerName,
                        hideBalance = hideBalance,
                        onToggleHideBalance = {
                            val hidden = !hideBalance
                            hideBalance = hidden
                            pairingStore.setHideBalance(hidden)
                        },
                        onOpenApps = onOpenApps,
                        onOpenNotificationSettings = onOpenNotificationSettings,
                    )
                }
            }
        }

        if (tab == HistoryTab.TODAY && onOpenQr != null && onOpenHistory != null) {
            item {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    HomeAction(R.drawable.ic_qr, stringResource(R.string.nav_qr), onOpenQr, Modifier.weight(1f))
                    HomeAction(R.drawable.ic_list, stringResource(R.string.nav_history), onOpenHistory, Modifier.weight(1f))
                    HomeAction(R.drawable.ic_settings, stringResource(R.string.settings_open), onOpenSettings, Modifier.weight(1f))
                }
            }
        }

        if (list == null) {
            item {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 24.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    CircularProgressIndicator(color = MaterialTheme.colorScheme.primary)
                }
            }
        } else if (showsPaymentCards(tab)) {
            // "Historial": the stored evidence list, newest first, detail on
            // tap. The search and app filter only change what is painted; the
            // stored rows, export and clear action are untouched.
            val visible = filtered.orEmpty()
            if (visible.isEmpty()) {
                item {
                    TabEmpty(
                        stringResource(
                            if (query.isBlank() && appFilter.isBlank()) {
                                R.string.history_all_empty
                            } else {
                                R.string.history_search_empty
                            },
                        ),
                    )
                }
            } else {
                item {
                    AccentBand {
                        Text(
                            text = pluralStringResource(
                                R.plurals.history_all_count,
                                visible.size,
                                visible.size,
                            ),
                            style = MaterialTheme.typography.titleMedium,
                            color = QrLibreColors.HeroInk,
                        )
                    }
                }
                items(visible, key = { capture -> capture.id }) { capture ->
                    CaptureListRow(
                        capture = capture,
                        onOpen = { openCapture = capture },
                        modifier = Modifier.animateItem(),
                    )
                }
            }
        } else {
            // "Hoy" is the hero alone: the day's total and the state of the
            // listener. A day without credits gets one quiet line instead of
            // cards; the hero already explains any unfinished setup.
            if (presentation.showEmptyHistory) {
                item { TodayQuietLine() }
            }
        }
    }

    if (confirmClear) {
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            title = { Text(stringResource(R.string.history_clear_title)) },
            text = { Text(stringResource(R.string.history_clear_body)) },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmClear = false
                        scope.launch {
                            withContext(Dispatchers.IO) { db.clear() }
                            CaptureEvents.notifyChanged()
                        }
                    },
                ) {
                    Text(stringResource(R.string.history_clear_confirm))
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmClear = false }) {
                    Text(stringResource(R.string.history_cancel))
                }
            },
        )
    }
}

/**
 * The speaker's hero: this phone sounds, it never captures. Only the link to
 * the capture phone matters here, so no listener state, capture count or
 * selected-app count is painted.
 */
@Composable
private fun SpeakerHero(connection: SpeakerConnection, peerName: String?) {
    FlatCard {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    modifier = Modifier
                        .size(8.dp)
                        .clip(CircleShape)
                        .background(QrLibreColors.Lime),
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = stringResource(R.string.hero_speaker_title),
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurface,
                )
            }
            if (!peerName.isNullOrBlank()) {
                Text(
                    text = peerName,
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.onSurface,
                )
            }
            SpeakerLinkLine(connection = connection, peerName = peerName)
            Text(
                text = stringResource(R.string.hero_speaker_note),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * The single link line. An idle service with a stored peer is still looking
 * for it, so it must not claim the pairing is gone; only a phone with no peer
 * reads "Desemparejado".
 */
@Composable
private fun SpeakerLinkLine(connection: SpeakerConnection, peerName: String?) {
    val text = when (connection) {
        SpeakerConnection.CONNECTED ->
            peerName?.takeIf { it.isNotBlank() }?.let { name ->
                stringResource(R.string.hero_speaker_linked, name)
            } ?: stringResource(R.string.pairing_speaker_link_connected)

        SpeakerConnection.CONNECTING -> stringResource(R.string.hero_speaker_searching)

        SpeakerConnection.DISCONNECTED -> stringResource(R.string.hero_speaker_searching)

        SpeakerConnection.IDLE ->
            if (peerName.isNullOrBlank()) {
                stringResource(R.string.hero_speaker_unpaired)
            } else {
                stringResource(R.string.hero_speaker_searching)
            }
    }
    Text(
        text = text,
        style = MaterialTheme.typography.bodySmall,
        color = when (connection) {
            // A dark green keeps the linked state readable on the light card.
            SpeakerConnection.CONNECTED -> QrLibreColors.Green
            SpeakerConnection.CONNECTING,
            SpeakerConnection.DISCONNECTED,
            SpeakerConnection.IDLE,
            -> MaterialTheme.colorScheme.onSurfaceVariant
        },
    )
}

@Composable
private fun HeroCard(
    status: ListenerUiState,
    emailOnly: Boolean,
    emailWatch: Boolean,
    todayTotal: Long?,
    todayCount: Long?,
    selectedApps: Int,
    announcingLocally: Boolean,
    peerName: String?,
    hideBalance: Boolean,
    onToggleHideBalance: () -> Unit,
    onOpenApps: () -> Unit,
    onOpenNotificationSettings: () -> Unit,
) {
    // The lite edition has no listener to set up: its money arrives through
    // the email watch, so the panel is always the money summary.
    if (emailOnly) {
        ActiveSummary(
            todayTotal = todayTotal,
            todayCount = todayCount,
            selectedApps = selectedApps,
            announcingLocally = announcingLocally,
            peerName = peerName,
            hideBalance = hideBalance,
            onToggleHideBalance = onToggleHideBalance,
            emailOnly = true,
            emailWatch = emailWatch,
        )
        return
    }
    when (status) {
        ListenerUiState.PERMISSION_MISSING -> PermissionCard(
            onOpenNotificationSettings = onOpenNotificationSettings,
        )

        ListenerUiState.NO_APPS -> SetupCard(
            title = stringResource(R.string.apps_headline),
            body = stringResource(R.string.apps_explanation),
            actionLabel = stringResource(R.string.hero_no_apps_action),
            onAction = onOpenApps,
        )

        ListenerUiState.CONNECTING -> StatusCard(
            title = stringResource(R.string.hero_connecting),
            body = stringResource(R.string.hero_connecting_body),
            actionLabel = stringResource(R.string.hero_connecting_action),
            onAction = onOpenNotificationSettings,
        )

        ListenerUiState.ACTIVE -> ActiveSummary(
            todayTotal = todayTotal,
            todayCount = todayCount,
            selectedApps = selectedApps,
            announcingLocally = announcingLocally,
            peerName = peerName,
            hideBalance = hideBalance,
            onToggleHideBalance = onToggleHideBalance,
        )
    }
}

/** Compact permission card: the single primary action is the system grant. */
@Composable
private fun PermissionCard(onOpenNotificationSettings: () -> Unit) {
    FlatCard {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = stringResource(R.string.permission_missing_headline),
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Text(
                text = stringResource(R.string.permission_missing),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Button(
                onClick = onOpenNotificationSettings,
                modifier = Modifier.padding(top = 4.dp),
            ) {
                Text(stringResource(R.string.permission_grant_action))
            }
        }
    }
}

/** Compact first-run card with one primary setup action. */
@Composable
private fun SetupCard(
    title: String,
    body: String,
    actionLabel: String,
    onAction: () -> Unit,
) {
    FlatCard {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Text(
                text = body,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Button(
                onClick = onAction,
                modifier = Modifier.padding(top = 4.dp),
            ) {
                Text(actionLabel)
            }
        }
    }
}

/**
 * Compact active summary shaped like the reference "money grows every day"
 * card, moved to the light theme: a white card with a hairline border, a small
 * muted uppercase label, the big daily total in near-black and two muted lines.
 * Lime is no longer the card surface; it stays for the bell badge and the
 * active-state accents elsewhere.
 */
@Composable
private fun ActiveSummary(
    todayTotal: Long?,
    todayCount: Long?,
    selectedApps: Int,
    announcingLocally: Boolean,
    peerName: String?,
    hideBalance: Boolean,
    onToggleHideBalance: () -> Unit,
    emailOnly: Boolean = false,
    emailWatch: Boolean = false,
) {
    // An em dash means "not known yet": neither the total nor the count is
    // reported as a confirmed zero before the SQL read. A known total goes
    // through the presentation helpers so the visible figure and the spoken
    // one can never disagree about the mask.
    val totalText = todayTotal?.let { heroAmountText(it, hideBalance) } ?: "—"
    val quantity = todayCount?.coerceIn(0L, Int.MAX_VALUE.toLong())?.toInt()
    val paymentsText = if (quantity != null) {
        pluralStringResource(R.plurals.hero_today_payments, quantity, todayCount)
    } else {
        stringResource(R.string.hero_today_pending)
    }
    val appsText = pluralStringResource(R.plurals.hero_apps_count, selectedApps, selectedApps)
    // Where this phone's notices go: out loud here, to the paired speaker, or
    // nowhere yet while it is still unpaired.
    val statusText = when {
        emailOnly && emailWatch -> stringResource(R.string.hero_email_watch_on)
        emailOnly -> stringResource(R.string.hero_email_watch_off)
        announcingLocally -> stringResource(R.string.hero_announcing_local)
        !peerName.isNullOrBlank() -> stringResource(R.string.hero_sending_to_speaker)
        else -> stringResource(R.string.hero_listening)
    }
    val statusLine = if (emailOnly) {
        statusText
    } else {
        stringResource(R.string.hero_status_line, statusText, appsText)
    }
    // One merged accessibility node: TalkBack reads the status, the total, the
    // payment count and the app count in a single pass instead of disconnected
    // fragments. While the balance is hidden the counts lose their digits too,
    // so no number in the merged description can imply the masked total.
    val amountDescription = todayTotal?.let { heroAmountDescription(it, hideBalance) }
        ?: stringResource(R.string.hero_amount_pending)
    val spokenPayments = if (!hideBalance) {
        paymentsText
    } else if (quantity != null) {
        pluralStringResource(R.plurals.hero_today_payments_spoken_hidden, quantity)
    } else {
        stringResource(R.string.hero_today_pending)
    }
    val spokenApps = if (hideBalance) {
        pluralStringResource(R.plurals.hero_apps_count_spoken_hidden, selectedApps)
    } else {
        appsText
    }
    val spokenSummary = if (emailOnly) {
        stringResource(
            R.string.hero_active_summary_email,
            statusText,
            amountDescription,
            spokenPayments,
        )
    } else {
        stringResource(
            R.string.hero_active_summary,
            statusText,
            amountDescription,
            spokenPayments,
            spokenApps,
        )
    }
    val ink = QrLibreColors.BrandBlue
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(MaterialTheme.shapes.large)
            .background(
                Brush.linearGradient(
                    listOf(QrLibreColors.LimeSoft, MaterialTheme.colorScheme.surface),
                ),
            )
            .border(1.dp, MaterialTheme.colorScheme.outlineVariant, MaterialTheme.shapes.large),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            // The eye sits on the "HOY" row, right-aligned, with a full 48dp
            // target. It stays outside the merged summary below: a screen
            // reader must be able to focus and press it.
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(8.dp))
                        .background(QrLibreColors.Lime)
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                ) {
                    Text(
                        text = stringResource(R.string.history_label_today),
                        style = MaterialTheme.typography.labelSmall,
                        color = QrLibreColors.OnLime,
                    )
                }
                Spacer(Modifier.weight(1f))
                val toggleLabel = stringResource(
                    if (hideBalance) R.string.hero_show_balance else R.string.hero_hide_balance,
                )
                IconButton(
                    onClick = onToggleHideBalance,
                    modifier = Modifier
                        .size(48.dp)
                        .semantics {
                            contentDescription = toggleLabel
                        },
                ) {
                    Icon(
                        painter = painterResource(
                            if (hideBalance) R.drawable.ic_eye_off else R.drawable.ic_eye,
                        ),
                        contentDescription = null,
                        tint = muted,
                        modifier = Modifier.size(24.dp),
                    )
                }
            }
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clearAndSetSemantics { contentDescription = spokenSummary },
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    // 44sp with tabular figures fits "$ 1.250.000" on one line
                    // on a 392dp-wide phone without ever shrinking a real
                    // amount. The bullet mask keeps the same weight.
                    text = totalText,
                    style = MaterialTheme.typography.displayMedium.copy(
                        fontSize = 44.sp,
                        lineHeight = 48.sp,
                        letterSpacing = (-1.5).sp,
                    ),
                    color = ink,
                    maxLines = 1,
                )
                Text(
                    text = paymentsText,
                    style = MaterialTheme.typography.bodyMedium,
                    color = muted,
                )
                Text(
                    text = statusLine,
                    style = MaterialTheme.typography.bodySmall,
                    color = muted,
                    modifier = Modifier.padding(top = 8.dp),
                )
            }
        }
    }
}

/** A plain surface card with one primary action, used by CONNECTING. */
@Composable
private fun StatusCard(
    title: String,
    body: String,
    actionLabel: String,
    onAction: () -> Unit,
) {
    FlatCard {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Text(
                text = body,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Button(
                onClick = onAction,
                modifier = Modifier.padding(top = 4.dp),
            ) {
                Text(actionLabel)
            }
        }
    }
}

/** "Historial"'s empty card: no stored avisos of any kind yet. */
@Composable
private fun TabEmpty(message: String) {
    FlatCard {
        Text(
            text = message,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 24.dp),
        )
    }
}

/**
 * The one line "Hoy" adds under the hero on a day without credits. It is plain
 * muted text, not a card: the hero is the only card the tab paints.
 */
@Composable
private fun TodayQuietLine() {
    Text(
        text = stringResource(R.string.history_today_empty),
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        textAlign = TextAlign.Center,
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 4.dp, bottom = 8.dp),
    )
}

/**
 * One stored capture inside the "Historial" tab: app, date and time, and a
 * three-line preview. This tab lists credits, debits and marketing alike; only
 * "Hoy" reads through the credit rule.
 */
@Composable
private fun CaptureListRow(
    capture: Capture,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clickable(
                onClickLabel = stringResource(R.string.history_open_detail),
                onClick = onOpen,
            )
            .padding(vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                text = capture.app,
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Spacer(Modifier.width(12.dp))
            Text(
                text = formatTimestamp(capture.epochMs),
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Text(
            text = capture.body.ifEmpty { capture.title },
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 3,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** One completed read of the table for the screen; null fields are unknown. */
private data class LoadedHistory(
    val recent: List<Capture>,
    val total: Long?,
    val count: Long?,
)

/** The production classification rule shared by the list and its counter. */
private fun classifyCapture(capture: Capture): NoticeKind =
    classifyNotice(capture.packageName, capture.title, capture.body)

private fun formatTimestamp(epochMs: Long): String =
    SimpleDateFormat("HH:mm dd/MM", Locale.getDefault()).format(Date(epochMs))

/** Real shortcuts only; no placeholder routes or financial state. */
@Composable
private fun HomeAction(
    icon: Int,
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .clip(MaterialTheme.shapes.medium)
            .clickable(onClick = onClick)
            .padding(horizontal = 4.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Box(
            modifier = Modifier.size(52.dp).clip(CircleShape).background(QrLibreColors.LimeSoft),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(icon), contentDescription = null, tint = QrLibreColors.BrandBlue, modifier = Modifier.size(25.dp))
        }
        Text(label, style = MaterialTheme.typography.labelMedium, color = QrLibreColors.Text, textAlign = TextAlign.Center)
    }
}
