package co.asssie.qrlibre.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import co.asssie.qrlibre.BuildConfig
import co.asssie.qrlibre.R
import co.asssie.qrlibre.data.Capture
import co.asssie.qrlibre.data.CaptureEvents
import co.asssie.qrlibre.data.CapturesDb
import co.asssie.qrlibre.data.DeviceRole
import co.asssie.qrlibre.data.DeviceTokenStore
import co.asssie.qrlibre.data.ImportSummary
import co.asssie.qrlibre.data.PairingStore
import co.asssie.qrlibre.data.exportCaptures
import co.asssie.qrlibre.data.exportFileName
import co.asssie.qrlibre.data.parseImport
import co.asssie.qrlibre.pairing.pairingSummary
import co.asssie.qrlibre.speaker.SpeakerService
import co.asssie.qrlibre.speaker.VoicePreferences
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
internal fun SettingsScreen(
    selectedApps: Int,
    onOpenApps: () -> Unit,
    onOpenPairing: () -> Unit,
    onOpenDisplay: () -> Unit,
    onOpenValidation: () -> Unit,
    onOpenPrivacy: () -> Unit,
    onBack: () -> Unit,
    loadCaptures: suspend () -> List<Capture>,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val voicePrefs = remember(context) { VoicePreferences(context) }
    var repeatCount by remember { mutableStateOf(voicePrefs.count) }
    var repeatGap by remember { mutableStateOf(voicePrefs.seconds) }
    val version by CaptureEvents.version.collectAsStateWithLifecycle()
    // Read on entry, so returning from Emparejamiento shows the current role
    // and peer. Leaving Settings drops this state with the composition.
    val validationStore = remember(context) { DeviceTokenStore(context) }
    val validationConnected = remember(validationStore) { validationStore.hasToken() }
    val pairingStore = remember(context) { PairingStore(context) }
    val pairing = remember(pairingStore) {
        pairingSummary(pairingStore.role(), pairingStore.peer())
    }
    // Read on every entry so returning from the display screen shows the name
    // the pairer just persisted.
    val displayId = pairingStore.displayId()
    // A bonded display is another destination, so local announcing has no
    // effect while it is stored, exactly like a paired speaker.
    val displayBonded = pairingStore.displayAddress() != null
    // The switch paints the effective state: a paired capture delegates, so it
    // reads off even while the stored preference stays on for a later unpair.
    var announceLocal by remember(pairingStore) { mutableStateOf(pairingStore.announceLocal()) }
    val announceAvailable = pairing.peerName == null && !displayBonded
    // Read on entry and whenever the table changes, so the action never offers
    // a stale list. Leaving Settings drops this state with the composition.
    var captures by remember { mutableStateOf<List<Capture>?>(null) }
    var exporting by remember { mutableStateOf(false) }
    var feedback by remember { mutableStateOf<ExportFeedback?>(null) }
    // The rows the user confirmed in the picker, so the written file is exactly
    // the snapshot the button described even if the table changes while the
    // system dialog is open.
    var pendingExport by remember { mutableStateOf<List<Capture>?>(null) }

    LaunchedEffect(version) {
        captures = try {
            loadCaptures()
        } catch (_: Exception) {
            // A failed read is unknown, not an empty history. The action stays
            // disabled rather than claiming there is nothing to export.
            null
        }
    }

    val createDocument = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("text/plain"),
    ) { uri ->
        val rows = pendingExport
        pendingExport = null
        if (uri == null || rows == null) {
            // Cancelled in the system picker: no success and no error message.
            exporting = false
            return@rememberLauncherForActivityResult
        }
        scope.launch {
            val written = withContext(Dispatchers.IO) {
                try {
                    val document = exportCaptures(rows).toByteArray(Charsets.UTF_8)
                    context.contentResolver.openOutputStream(uri)?.use { out ->
                        out.write(document)
                        out.flush()
                    } != null
                } catch (_: Exception) {
                    false
                }
            }
            exporting = false
            feedback = if (written) ExportFeedback.DONE else ExportFeedback.FAILED
        }
    }

    val rows = captures

    var importing by remember { mutableStateOf(false) }
    var importFeedback by remember { mutableStateOf<ImportFeedback?>(null) }
    val openDocument = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri == null) {
            importing = false
            return@rememberLauncherForActivityResult
        }
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                try {
                    val text = context.contentResolver.openInputStream(uri)
                        ?.bufferedReader(Charsets.UTF_8)
                        ?.use { it.readText() }
                        ?: return@withContext null
                    val parsed = parseImport(text)
                    CapturesDb.get(context)
                        .importCaptures(parsed.captures)
                        .copy(invalid = parsed.invalid)
                } catch (_: Exception) {
                    null
                }
            }
            importing = false
            importFeedback = result?.let { ImportFeedback.Done(it) } ?: ImportFeedback.Failed
            if (result != null) CaptureEvents.notifyChanged()
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        BackHeader(
            onBack = onBack,
            title = stringResource(R.string.settings_title),
            modifier = Modifier.padding(start = 8.dp, end = 20.dp, top = 8.dp),
        )
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 32.dp),
        ) {
            if (!BuildConfig.LITE) {
                EnvaxReceiverSetup()
                SettingsDivider()
                SettingsRow(
                    title = stringResource(R.string.apps_headline),
                    detail = pluralStringResource(
                        R.plurals.apps_selected_summary,
                        selectedApps,
                        selectedApps,
                    ),
                    onClick = onOpenApps,
                )
                SettingsDivider()
                SettingsRow(
                    title = stringResource(R.string.pairing_title),
                    detail = pairingSettingsDetail(pairing),
                    onClick = onOpenPairing,
                )
                SettingsDivider()
                SettingsRow(
                    title = stringResource(R.string.display_title),
                    detail = if (displayId == null) {
                        stringResource(R.string.display_settings_unpaired)
                    } else {
                        stringResource(R.string.display_settings_paired, displayId)
                    },
                    onClick = onOpenDisplay,
                )
                SettingsDivider()
            }
            if (BuildConfig.LITE) {
                SettingsRow(
                    title = stringResource(R.string.validation_title),
                    detail = stringResource(
                        if (validationConnected) {
                            R.string.validation_detail_connected
                        } else {
                            R.string.validation_detail
                        },
                    ),
                    onClick = onOpenValidation,
                )
                SettingsDivider()
            }
            if (!BuildConfig.LITE && pairing.role == DeviceRole.CAPTURE) {
                SettingsToggleRow(
                    title = stringResource(R.string.announce_local_title),
                    detail = when {
                        pairing.peerName != null ->
                            stringResource(R.string.announce_local_delegated)

                        displayBonded ->
                            stringResource(R.string.announce_local_display)

                        else -> null
                    },
                    checked = announceLocal && announceAvailable,
                    enabled = announceAvailable,
                    onCheckedChange = { enabled ->
                        pairingStore.setAnnounceLocal(enabled)
                        announceLocal = enabled
                        // The service owns the voice, so the toggle is applied
                        // by reconciling it now instead of on the next launch.
                        SpeakerService.reconcile(context)
                    },
                )
                SettingsDivider()
            }
            if (!BuildConfig.LITE) {
                SettingsRow(title = "Cantidad de anuncios", detail = "$repeatCount veces · toca para cambiar", onClick = {
                    val choices = listOf(1, 2, 3, 5)
                    repeatCount = choices[(choices.indexOf(repeatCount)+1)%choices.size]
                    voicePrefs.count = repeatCount
                })
                SettingsDivider()
                SettingsRow(title = "Intervalo entre anuncios", detail = "$repeatGap segundos después de la voz · toca para cambiar", onClick = {
                    val choices = listOf(3, 5, 10, 15, 30)
                    repeatGap = choices[(choices.indexOf(repeatGap)+1)%choices.size]
                    voicePrefs.seconds = repeatGap
                })
                SettingsDivider()
            }
            SettingsRow(
                title = stringResource(R.string.privacy_headline),
                onClick = onOpenPrivacy,
            )
            SettingsDivider()
            // The document is built from the rows loaded on entry. The system
            // picker owns the destination; no storage permission and no share
            // sheet are involved.
            Column(
                modifier = Modifier.padding(top = 16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Button(
                    onClick = {
                        val snapshot = rows
                        if (!snapshot.isNullOrEmpty()) {
                            feedback = null
                            pendingExport = snapshot
                            exporting = true
                            try {
                                createDocument.launch(
                                    exportFileName(System.currentTimeMillis()),
                                )
                            } catch (_: Exception) {
                                // No document provider to handle the request.
                                pendingExport = null
                                exporting = false
                                feedback = ExportFeedback.FAILED
                            }
                        }
                    },
                    enabled = !rows.isNullOrEmpty() && !exporting,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = stringResource(R.string.settings_export),
                        style = MaterialTheme.typography.labelLarge,
                    )
                }
                when {
                    feedback == ExportFeedback.DONE -> Text(
                        text = stringResource(R.string.settings_export_done),
                        style = MaterialTheme.typography.bodySmall,
                        color = QrLibreColors.Green,
                    )

                    feedback == ExportFeedback.FAILED -> Text(
                        text = stringResource(R.string.settings_export_failed),
                        style = MaterialTheme.typography.bodySmall,
                        color = QrLibreColors.DangerText,
                    )

                    rows != null && rows.isEmpty() -> Text(
                        text = stringResource(R.string.settings_export_empty),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )

                    rows != null -> Text(
                        text = stringResource(R.string.settings_export_hint),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            Column(
                modifier = Modifier.padding(top = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Button(
                    onClick = {
                        importFeedback = null
                        importing = true
                        try {
                            openDocument.launch(arrayOf("*/*"))
                        } catch (_: Exception) {
                            importing = false
                            importFeedback = ImportFeedback.Failed
                        }
                    },
                    enabled = !importing,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = stringResource(R.string.settings_import),
                        style = MaterialTheme.typography.labelLarge,
                    )
                }
                when (val result = importFeedback) {
                    is ImportFeedback.Done -> Text(
                        text = stringResource(
                            R.string.settings_import_done,
                            result.summary.imported,
                            result.summary.skipped,
                            result.summary.invalid,
                        ),
                        style = MaterialTheme.typography.bodySmall,
                        color = QrLibreColors.Green,
                    )

                    ImportFeedback.Failed -> Text(
                        text = stringResource(R.string.settings_import_failed),
                        style = MaterialTheme.typography.bodySmall,
                        color = QrLibreColors.DangerText,
                    )

                    null -> Text(
                        text = stringResource(R.string.settings_import_hint),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

private enum class ExportFeedback { DONE, FAILED }

private sealed interface ImportFeedback {
    data class Done(val summary: ImportSummary) : ImportFeedback
    data object Failed : ImportFeedback
}

@Composable
private fun SettingsRow(
    title: String,
    onClick: () -> Unit,
    detail: String? = null,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            if (detail != null) {
                Text(
                    text = detail,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        Spacer(Modifier.width(12.dp))
        Icon(
            painter = painterResource(R.drawable.ic_chevron_right),
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(20.dp),
        )
    }
}

@Composable
private fun SettingsToggleRow(
    title: String,
    checked: Boolean,
    enabled: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    detail: String? = null,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .toggleable(
                value = checked,
                enabled = enabled,
                role = Role.Switch,
                onValueChange = onCheckedChange,
            )
            .padding(vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            if (detail != null) {
                Text(
                    text = detail,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        Spacer(Modifier.width(12.dp))
        // The row owns the toggle and its accessibility state; the switch is
        // only its visual indicator, so it is not focusable on its own.
        Switch(
            checked = checked,
            onCheckedChange = null,
            enabled = enabled,
        )
    }
}

@Composable
private fun SettingsDivider() {
    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
}
