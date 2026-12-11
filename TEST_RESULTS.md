# ENVAX Pay — resultados de pruebas

## PASS con evidencia previa

| Suite | Comando | Resultado |
|---|---|---|
| Web typecheck | `npm.cmd run typecheck` desde `web` | PASS |
| Web unit/integration | `npm.cmd test` desde `web` | PASS actual: 7 archivos / 32 tests; requirió ejecución fuera del sandbox por un `esbuild` Access Denied del entorno |
| Android full | `testFullDebugUnitTest` | PASS: 386 tests |
| Android lite | `testLiteDebugUnitTest` | PASS: 386 tests |
| Android debug | `assembleFullDebug` | PASS histórico |
| SQL 001–020 | PostgreSQL temporal aislado | PASS de compilación |
| P0 verify | `verify_pilot_smoke.sql` | PASS con usuarios sintéticos y rollback |
| P0 notification sync | `notification_sync_smoke.sql` | PASS con usuarios sintéticos y rollback |

## NOT RUN / BLOCKED

- Supabase/PostgREST remoto: NOT RUN; falta autenticación y proyecto.
- Runner Docker completo: BLOCKED; Docker daemon no disponible.
- Concurrencia real entre dos solicitudes HTTP: NOT RUN.
- Emulador Android: BLOCKED; ningún dispositivo en `adb devices`.
- Teléfono físico, Bluetooth y notificaciones reales: NOT RUN.
- E2E propietario/cajero: NOT RUN.
- Release firmada: BLOCKED por keystore.

Los PASS aislados usan datos sintéticos `.invalid` y rollback; no son certificación bancaria.

