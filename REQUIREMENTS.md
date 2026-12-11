# ENVAX Pay — requisitos verificables

Estados: `PASS` = evidencia ejecutada; `PARTIAL` = código y pruebas parciales; `BLOCKED` = falta dependencia; `NOT IMPLEMENTED` = no existe.

| Requisito | Estado | Evidencia / archivo |
|---|---|---|
| Autenticación de sesiones | PARTIAL | `web/src/auth/`, Supabase client |
| Organizaciones y empleados | PARTIAL | `web/src/access/`, migraciones 006/008 |
| Cuentas bancarias/cajas | PASS aislado | migraciones 001/013, smoke tests |
| Separación por workspace | PASS aislado | RLS/RPC y `workspace_access_smoke.sql` |
| Vinculación de dispositivos | PASS aislado | migración 018 y `notification_sync_smoke.sql` |
| Selección de aplicaciones | PASS unitario | `SelectedApps`, `AppsScreen`, tests Android |
| Captura Android autorizada | PARTIAL | `QrLibreNotificationListener`; falta prueba física |
| Parsers Nequi/Bre-B | PARTIAL | `ProviderVerifier`, `BreB*`; falta muestra real |
| Parsers Bancolombia/Daviplata | NOT VERIFIED | no hay certificación con muestras reales |
| Sincronización autenticada | PARTIAL | `EnvaxSyncClient`, outbox/coordinator; remoto NOT RUN |
| Comprobantes privados | PARTIAL | `VerifyPanel`, RPC de evidencia; remoto NOT RUN |
| Referencias A2/A7/A8 | PASS aislado | contrato de evidencia/conciliación |
| Conciliación automática propuesta | PASS aislado | migraciones 018/019/020 |
| Revisión humana obligatoria | PASS aislado | smoke P0 |
| Prevención de duplicados/reuso | PASS aislado | fingerprints, idempotencia y verify smoke |
| Voz y repetición | PASS unitario | `RepeatPlan`, `VoiceWorker`, tests Android |
| Bluetooth | PARTIAL | pairing/speaker implementados; falta dispositivo físico |
| Historiales y reportes | PARTIAL | pantallas y RPCs financieras |
| Auditoría | PASS aislado | migración 012 y `audit_readonly_smoke.sql` |
| Offline/reintentos | PARTIAL | Android local data/sync; falta prueba de recuperación real |
| Concurrencia | PARTIAL | restricciones transaccionales; falta prueba concurrente remota |
| APK release | BLOCKED | falta keystore no-debug |
| URL pública HTTPS | BLOCKED | falta hosting/configuración |


