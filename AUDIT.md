# ENVAX Pay — auditoría técnica definitiva

Fecha de auditoría: 2026-12-10  
Rama auditada: `envax-pay/chatgpt-p0-sync`

## Resultado ejecutivo

ENVAX Pay tiene un núcleo funcional de Android, web y PostgreSQL/Supabase para el piloto de observación y conciliación humana. No es todavía una certificación bancaria ni una release de producción: faltan Supabase remoto, pruebas físicas, firma privada y publicación de una URL HTTPS.

## Arquitectura encontrada

- **Android:** `android/app/src/main/java/co/asssie/qrlibre/`; listener de notificaciones, selección de aplicaciones, observación local, outbox/sincronización, pairing Bluetooth, voz y cliente autenticado.
- **Web:** `web/src/`; autenticación Supabase, espacios, cuentas, operaciones, obligaciones, pagos, comprobantes y panel de conciliación.
- **Backend:** `backend/supabase/migrations/`; 20 migraciones, RLS y RPCs públicas autenticadas. El esquema `envax` no se expone directamente.
- **Pruebas:** `backend/tests/`, `android/app/src/test/` y `web/src/*.test.tsx`.

## Hallazgos principales

1. La frontera correcta es `notification_observation → payment_candidate → evidence → reconciliation`; una notificación o foto no contabiliza dinero por sí sola.
2. La idempotencia está implementada en dispositivos, observaciones, operaciones, obligaciones, pagos, asignaciones, anticipos y conciliaciones.
3. La aplicación evita duplicar maestros de ERP/caja: el piloto se limita a observación, evidencia y conciliación.
4. La compilación release está protegida contra debug keystore en `android/app/build.gradle.kts`.
5. `web/package.json` no tenía comando de producción; se agregó `npm run build`.

## Estado de evidencia

| Área | Estado | Evidencia | Límite |
|---|---|---|---|
| Android unitario full/lite | PASS | 386 tests por variante | No sustituye teléfono físico |
| Web typecheck/tests | PASS histórico | 32 tests en 7 archivos | Build debe ejecutarse con `npm run build` |
| Migraciones 001–020 | PASS aislado | PostgreSQL temporal con stubs Auth | No es Supabase/PostgREST remoto |
| Smoke P0 | PASS aislado | `verify_pilot_smoke.sql`, `notification_sync_smoke.sql` | Datos sintéticos y rollback |
| Supabase remoto | NOT RUN | CLI sin token al último intento | Requiere proyecto propio |
| Emulador ADB | BLOCKED | AVD existente no apareció en `adb devices` | Problema de AVD/locks del entorno |
| Release firmada | BLOCKED | Guard `requireEnvaxReleaseSigning` | Falta keystore propio |
| Producción | NOT RUN | Sin URL HTTPS ni prueba física | No declarar listo |

## Duplicación y dependencias

No se encontró integración obligatoria con Wappsi, Meta, DVR, APIs bancarias comerciales ni GitHub/Cloudflare Actions. La funcionalidad bancaria se basa en notificaciones autorizadas y revisión humana, no en acceso bancario directo.


