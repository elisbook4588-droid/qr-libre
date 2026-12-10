package co.asssie.qrlibre.ui

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import co.asssie.qrlibre.BuildConfig
import co.asssie.qrlibre.R
import co.asssie.qrlibre.data.AppVersionInfo
import co.asssie.qrlibre.data.BackendClient
import co.asssie.qrlibre.data.CapturesDb
import co.asssie.qrlibre.data.PairingStore
import co.asssie.qrlibre.data.SelectedApps
import co.asssie.qrlibre.data.SelectionEvents
import co.asssie.qrlibre.data.UpdatePromptStore
import co.asssie.qrlibre.notifications.ListenerUiState
import co.asssie.qrlibre.notifications.resolveListenerUiState
import co.asssie.qrlibre.notifications.shouldOpenAccessSettings
import co.asssie.qrlibre.speaker.SpeakerService
import co.asssie.qrlibre.speaker.shouldAnnounceLocally
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

@Composable
internal fun QrLibreApp(
    notificationAccess: Boolean,
    listenerConnected: Boolean,
    onOpenNotificationSettings: () -> Unit,
    breBShare: BreBShare? = null,
    crashReport: String? = null,
    onReportCrash: (String) -> Unit = {},
    onDismissCrash: () -> Unit = {},
    onboardingSeen: Boolean = true,
    onOnboardingSeen: () -> Unit = {},
) {
    var dest by rememberSaveable { mutableStateOf(Dest.HISTORY) }
    // Where back from Validación lands: Settings when it was opened there,
    // Home when the lite onboarding sent the owner straight to pairing.
    var validationParent by rememberSaveable { mutableStateOf(Dest.SETTINGS) }
    // The bottom bar's selection. Kept apart from [dest] so Settings and the
    // other pushed screens return to the root tab they were opened from.
    var rootTab by rememberSaveable { mutableStateOf(RootTab.INICIO) }
    var showOnboarding by rememberSaveable { mutableStateOf(!onboardingSeen) }
    if (showOnboarding) {
        if (BuildConfig.LITE) {
            LiteOnboardingScreen(
                onSkip = {
                    onOnboardingSeen()
                    showOnboarding = false
                },
                onFinish = { openPairing ->
                    onOnboardingSeen()
                    if (openPairing) {
                        validationParent = Dest.HISTORY
                        dest = Dest.VALIDATION
                    }
                    showOnboarding = false
                },
            )
        } else {
            OnboardingScreen(
                notificationAccess = notificationAccess,
                onOpenNotificationSettings = onOpenNotificationSettings,
                onSkip = {
                    onOnboardingSeen()
                    showOnboarding = false
                },
                onFinish = { openPairing ->
                    onOnboardingSeen()
                    if (openPairing) {
                        dest = Dest.PAIRING
                    }
                    showOnboarding = false
                },
            )
        }
        return
    }
    val context = LocalContext.current
    // A new release is a public fact: one request on launch, no identifiers.
    // Offline or failed checks leave the app exactly as it is.
    var updateInfo by remember { mutableStateOf<AppVersionInfo?>(null) }
    var showUpdate by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        if (!BuildConfig.LITE) return@LaunchedEffect
        val info = withContext(Dispatchers.IO) { BackendClient().appVersion() }
            ?: return@LaunchedEffect
        if (!isNewerVersion(info.latest, BuildConfig.VERSION_NAME)) return@LaunchedEffect
        val forced = isNewerVersion(info.minimum, BuildConfig.VERSION_NAME)
        if (!forced && UpdatePromptStore(context).dismissedVersion() == info.latest) {
            return@LaunchedEffect
        }
        updateInfo = info
        showUpdate = true
    }
    LaunchedEffect(dest) {
        // A restored navigation state must not expose the upstream email
        // validation flow in ENVAX Pay, even if it was saved by an older build.
        if (!BuildConfig.LITE && dest == Dest.VALIDATION) dest = Dest.SETTINGS
    }
    val motionEnabled = rememberMotionEnabled()
    val density = LocalDensity.current
    // The keyboard is measured in pixels. The apps list keeps collapsing its
    // chrome while it is up; the root bottom bar stays above the keyboard.
    val imeVisible = WindowInsets.ime.getBottom(density) > 0
    // SelectedApps notifies SelectionEvents centrally, so read the count keyed
    // by that version instead of snapshotting the preferences once.
    val selectionVersion by SelectionEvents.version.collectAsStateWithLifecycle()
    val selectedApps = remember(selectionVersion) {
        SelectedApps(context).selected().size
    }
    val listenerStatus = remember(notificationAccess, listenerConnected, selectedApps) {
        resolveListenerUiState(
            accessGranted = notificationAccess,
            listenerConnected = listenerConnected,
            selectedApps = selectedApps,
        )
    }
    // The Historial hero depends on the persisted role, not on the listener:
    // a speaker never captures. The role and the peer are re-read whenever the
    // destination changes, so a role chosen on the pairing screen shows up on
    // the way back without another activity resume.
    val pairingStore = remember(context) { PairingStore(context) }
    val role = remember(dest) { pairingStore.role() }
    val peer = remember(dest) { pairingStore.peer() }
    val peerName = peer?.name
    // Local announcing is a persisted choice, so it is re-read with the role
    // and peer whenever the destination changes.
    val announcingLocally = shouldAnnounceLocally(
        role = role,
        peer = peer,
        enabled = remember(dest) { pairingStore.announceLocal() },
        displayBonded = remember(dest) { pairingStore.displayAddress() != null },
    )
    // The service owns the link; the screen only paints its published state.
    val speakerState by SpeakerService.state.collectAsStateWithLifecycle()

    // A granted-but-unbound listener is not something the user can wait out.
    // Once a capture phone sits on Inicio in CONNECTING for the grace period,
    // the shell opens the screen where the access can be re-enabled. The
    // single-shot flag lives here, not in HistoryScreen, so leaving and
    // re-entering the screen cannot fire a second redirect. The timer only
    // runs while the app is RESUMED: a backgrounded app must never start an
    // activity, and the elapsed time does not grow while it is stopped.
    var accessSettingsOpened by rememberSaveable { mutableStateOf(false) }
    val lifecycleOwner = LocalLifecycleOwner.current
    val heroForRole = historyHeroFor(role)
    LaunchedEffect(dest, rootTab, heroForRole, listenerStatus, accessSettingsOpened, lifecycleOwner) {
        if (
            dest != Dest.HISTORY ||
            rootTab != RootTab.INICIO ||
            heroForRole != HistoryHero.CAPTURE ||
            listenerStatus != ListenerUiState.CONNECTING ||
            accessSettingsOpened
        ) {
            return@LaunchedEffect
        }
        var elapsedMs = 0L
        lifecycleOwner.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (!shouldOpenAccessSettings(listenerStatus, elapsedMs, accessSettingsOpened)) {
                delay(ACCESS_REDIRECT_TICK_MS)
                elapsedMs += ACCESS_REDIRECT_TICK_MS
            }
            // A later resume re-enters this block; the flag must hold then too.
            if (!accessSettingsOpened) {
                accessSettingsOpened = true
                onOpenNotificationSettings()
            }
        }
    }

    // A share lands on the QR tab from wherever the app was, including a
    // pushed Settings screen. The payload was already stored by the activity,
    // so the screen only needs to re-read it.
    LaunchedEffect(breBShare) {
        if (breBShare != null) {
            dest = Dest.HISTORY
            rootTab = RootTab.QR
        }
    }

    // Back walks one level down to Historial and only then lets the activity
    // finish. HistoryScreen still owns back for an open capture detail.
    BackHandler(enabled = dest != Dest.HISTORY) {
        if (dest == Dest.VALIDATION) {
            dest = validationParent
        } else {
            backDestination(dest)?.let { dest = it }
        }
    }

    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background,
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                // Landscape three-button navigation and display cutouts live on
                // the left or right edge. Apply only the horizontal safe-drawing
                // insets here: the top is already handled above and imePadding
                // owns the keyboard.
                .windowInsetsPadding(
                    WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal),
                )
                .imePadding(),
        ) {
            AnimatedContent(
                targetState = dest,
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f),
                transitionSpec = {
                    val direction = if (targetState.ordinal > initialState.ordinal) 1 else -1
                    sectionTransition(direction, motionEnabled)
                },
                label = "dest-content",
            ) { target ->
                when (target) {
                    Dest.HISTORY -> AnimatedContent(
                        targetState = rootTab,
                        modifier = Modifier.fillMaxSize(),
                        transitionSpec = {
                            val direction =
                                if (targetState.ordinal > initialState.ordinal) 1 else -1
                            sectionTransition(direction, motionEnabled)
                        },
                        label = "root-tab-content",
                    ) { tab ->
                        when (tab) {
                            // "Inicio" is the day's answer: the hero alone,
                            // with the capture states and the quiet empty line.
                            RootTab.INICIO -> HistoryScreen(
                                status = listenerStatus,
                                tab = HistoryTab.TODAY,
                                role = role,
                                speakerState = speakerState,
                                peerName = peerName,
                                announcingLocally = announcingLocally,
                                selectedApps = selectedApps,
                                emailOnly = BuildConfig.LITE,
                                onOpenNotificationSettings = onOpenNotificationSettings,
                                onOpenApps = { dest = Dest.APPS },
                                onOpenSettings = { dest = gearDestination(target) },
                                onOpenQr = { rootTab = RootTab.QR },
                                onOpenHistory = { rootTab = RootTab.HISTORIAL },
                            )

                            // "Historial" is the stored evidence list, every
                            // kind, with detail on tap.
                            RootTab.HISTORIAL -> HistoryScreen(
                                status = listenerStatus,
                                tab = HistoryTab.ALL,
                                role = role,
                                speakerState = speakerState,
                                peerName = peerName,
                                announcingLocally = announcingLocally,
                                selectedApps = selectedApps,
                                onOpenNotificationSettings = onOpenNotificationSettings,
                                onOpenApps = { dest = Dest.APPS },
                                onOpenSettings = { dest = gearDestination(target) },
                            )

                            RootTab.QR -> QrScreen(
                                onOpenSettings = { dest = gearDestination(target) },
                                share = breBShare,
                            )
                        }
                    }

                    Dest.SETTINGS -> SettingsScreen(
                        selectedApps = selectedApps,
                        onOpenApps = { dest = Dest.APPS },
                        onOpenPairing = { dest = Dest.PAIRING },
                        onOpenDisplay = { dest = Dest.DISPLAY },
                        onOpenValidation = {
                            validationParent = Dest.SETTINGS
                            dest = Dest.VALIDATION
                        },
                        onOpenPrivacy = { dest = Dest.PRIVACY },
                        onBack = { backDestination(Dest.SETTINGS)?.let { dest = it } },
                        loadCaptures = {
                            withContext(Dispatchers.IO) {
                                CapturesDb.get(context).recentCaptures()
                            }
                        },
                    )

                    Dest.PAIRING -> PairingScreen(
                        onBack = { backDestination(Dest.PAIRING)?.let { dest = it } },
                    )

                    Dest.DISPLAY -> DisplayScreen(
                        onBack = { backDestination(Dest.DISPLAY)?.let { dest = it } },
                    )

                    Dest.APPS -> AppsScreen(
                        imeVisible = imeVisible,
                        onBack = { backDestination(Dest.APPS)?.let { dest = it } },
                    )

                    Dest.PRIVACY -> PrivacyScreen(
                        onBack = { backDestination(Dest.PRIVACY)?.let { dest = it } },
                    )

                    Dest.VALIDATION -> ValidationScreen(
                        onBack = { dest = validationParent },
                    )
                }
            }

            // The bar belongs to the three roots only: pushed screens keep
            // their own back header and never show it.
            if (dest == Dest.HISTORY) {
                QrLibreBottomBar(
                    selected = rootTab,
                    onSelect = { rootTab = it },
                )
            }
        }
    }

    if (crashReport != null) {
        AlertDialog(
            onDismissRequest = onDismissCrash,
            title = { Text(stringResource(R.string.crash_report_title)) },
            text = { Text(stringResource(R.string.crash_report_body)) },
            confirmButton = {
                TextButton(onClick = { onReportCrash(crashReport) }) {
                    Text(stringResource(R.string.crash_report_send))
                }
            },
            dismissButton = {
                TextButton(onClick = onDismissCrash) {
                    Text(stringResource(R.string.crash_report_dismiss))
                }
            },
        )
    }

    val pendingUpdate = updateInfo
    if (showUpdate && pendingUpdate != null) {
        val forced = isNewerVersion(pendingUpdate.minimum, BuildConfig.VERSION_NAME)
        val dismiss = {
            UpdatePromptStore(context).dismiss(pendingUpdate.latest)
            showUpdate = false
        }
        val laterButton: (@Composable () -> Unit)? = if (forced) {
            null
        } else {
            {
                TextButton(onClick = dismiss) {
                    Text(stringResource(R.string.update_later))
                }
            }
        }
        AlertDialog(
            onDismissRequest = { if (!forced) dismiss() },
            title = { Text(stringResource(R.string.update_title)) },
            text = {
                Text(
                    pendingUpdate.message.ifBlank {
                        stringResource(R.string.update_body, pendingUpdate.latest)
                    },
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        openUpdate(context, updateUrl(pendingUpdate, BuildConfig.LITE))
                        if (!forced) dismiss()
                    },
                ) {
                    Text(stringResource(R.string.update_download))
                }
            },
            dismissButton = laterButton,
        )
    }
}

private fun openUpdate(context: android.content.Context, url: String) {
    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    try {
        context.startActivity(intent)
    } catch (_: ActivityNotFoundException) {
    }
}

/**
 * Granularity of the CONNECTING grace timer. A plain delay loop keeps the
 * elapsed time off the snapshot state, so a waiting screen does not recompose
 * once per tick.
 */
private const val ACCESS_REDIRECT_TICK_MS = 1_000L
