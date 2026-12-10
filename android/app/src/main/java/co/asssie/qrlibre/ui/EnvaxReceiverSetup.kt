package co.asssie.qrlibre.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import co.asssie.qrlibre.data.CapturesDb
import co.asssie.qrlibre.data.EnvaxDeviceCredentials
import co.asssie.qrlibre.data.EnvaxDeviceStore
import co.asssie.qrlibre.data.EnvaxSyncConfigStore
import co.asssie.qrlibre.data.EnvaxSyncRunner
import co.asssie.qrlibre.data.isEnvaxUuid
import co.asssie.qrlibre.data.validEnvaxEndpoint
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

@Composable
internal fun EnvaxReceiverSetup() {
    val context = LocalContext.current.applicationContext
    val scope = rememberCoroutineScope()
    var code by remember { mutableStateOf("") }
    var linked by remember { mutableStateOf(EnvaxDeviceStore(context).load() != null && EnvaxSyncConfigStore(context).load() != null) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }

    Column(Modifier.fillMaxWidth().padding(vertical = 12.dp)) {
        Text("ENVAX Pay receptor", style = MaterialTheme.typography.titleMedium)
        Text(if (linked) "Configurado localmente. La entrega al servidor debe comprobarse con una transferencia." else "Pega el código privado generado por el administrador en Validar pagos. Solo se compartirán avisos financieros reconocidos.")
        if (!linked) {
            OutlinedTextField(
                value = code,
                onValueChange = { code = it.take(8192) },
                label = { Text("Código privado") },
                visualTransformation = PasswordVisualTransformation(),
                modifier = Modifier.fillMaxWidth(),
                singleLine = true,
                enabled = !busy,
            )
            Button(enabled = !busy && code.isNotBlank(), onClick = {
                busy = true
                val input = code
                scope.launch {
                    val success = withContext(Dispatchers.IO) {
                        runCatching {
                            val data = JSONObject(input)
                            val url = data.getString("url").trim().trimEnd('/')
                            val anon = data.getString("anon")
                            val workspace = data.getString("workspace")
                            val device = data.getString("device")
                            val token = data.getString("token")
                            require(validEnvaxEndpoint(url) && anon.isNotBlank() &&
                                isEnvaxUuid(workspace) && isEnvaxUuid(device) && Regex("[0-9a-f]{64}").matches(token))
                            val store = EnvaxDeviceStore(context)
                            require(store.load() == null)
                            check(EnvaxSyncConfigStore(context).save(url, anon))
                            CapturesDb.get(context).quarantineUnboundObservations()
                            check(store.save(EnvaxDeviceCredentials(workspace, device, token)))
                            true
                        }.getOrDefault(false)
                    }
                    busy = false
                    if (success) {
                        code = ""
                        linked = true
                        message = "Receptor configurado. Activa el acceso a notificaciones y selecciona Nequi."
                        EnvaxSyncRunner.submit(context)
                    } else message = "No se pudo configurar. Revisa el código o la configuración existente."
                }
            }) { Text("Vincular receptor") }
        } else {
            Button(onClick = { EnvaxSyncRunner.submit(context); message = "Sincronización solicitada. Consulta el resultado en la web." }) { Text("Reintentar sincronización") }
        }
        if (message.isNotEmpty()) Text(message)
    }
}
