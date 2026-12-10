# ENVAX Pay — estado de desarrollo

- Última actualización: 2026-12-08
- Repositorio: https://github.com/elisbook4588-droid/qr-libre
- Rama local: `envax-pay/development` (seguimiento remoto configurado; no se hizo push)
Commit local anterior a esta iteración: `1c16139` (precisión monetaria). Ninguno fue publicado ni enviado al remoto.
Base del fork indicada por el historial del producto: `39e5ee10552c4608e343b3c754fe35d2175a0378`.

## Gates verificados en este entorno

| Gate | Estado | Evidencia / límite |
|---|---|---|
| Repo solicitado | PASS | Checkout existente reutilizado; remoto `envax-pay` apunta a la URL solicitada y la rama quedó al día con `git pull --ff-only`. No se creó otro repo ni se tocó `main`. |
| Preservación del checkout previo | PASS | Rama `envax-pay/v0.9.0` preservada; `release-verified/` sigue sin rastrear y no fue movida, borrada ni publicada. |
| Herramientas | PASS parcial | Git 2.45.1, Node 24.18.0, npm 11.9.0, JDK 17.0.18 y 21.0.6, Android SDK 35/36/37, Supabase CLI 2.78.1 y Docker 29.8 detectados. No hay `psql` host. |
| Supabase local | PASS | Configuración aislada `envax-pay-local`, puertos 55420–55429. Migraciones 001–017 aplicadas desde cero sobre PostgreSQL 17 local; no se contactó base productiva. |
| Smoke tests SQL | PASS | 15 suites: finanzas, aplicación posterior, traslados, reversos, accesos, operaciones, terceros, categorías, presupuestos, auditoría, saldos, cuotas, precisión monetaria y anticipos formalizados. Usuarios sintéticos `.invalid`; rollback por escenario. |
| Lint SQL | PASS | `supabase db lint --workdir backend --local --fail-on error`: “No schema errors found” con migraciones 001–017. |
| Frontend tests / typecheck | PASS | En `web/`: Vitest 7 archivos / 32 pruebas y `npm run typecheck` PASS. Sin build ni deploy. |
| PostgREST HTTP local | PASS | `backend/tests/postgrest_smoke.ps1`: 22 comprobaciones con Auth owner/cashier/outsider, permisos, RPCs financieras, cronogramas, anticipos y saldo exacto superior a `Number.MAX_SAFE_INTEGER`. Host/puerto de loopback validados antes de enviar HTTP; claves sólo en memoria. |
| Android unit tests | PASS de referencia; cambios actuales NOT RUN | `testFullDebugUnitTest` pasó antes de los cambios actuales: 379 tests, 0 fallos, 0 errores, 0 omitidos. El cambio de aislamiento full/Lite requiere ejecutar nuevamente `testFullUnitTest` y `testLiteUnitTest`; no se ejecutó por la regla local de no construir después de cambios. |
| Android APK de esta rama | NOT RUN | No se compiló APK desde `envax-pay/development`. El APK antiguo de `release-verified/` pertenece al checkout previo y no se atribuye a esta rama. |
| Teléfono Android | BLOCKED | `adb devices -l` no encontró dispositivo conectado; no hay verificación física de notificaciones, TTS, Bluetooth o permisos. |
| Supabase remoto / cuenta | NOT RUN | No se vinculó ni modificó un proyecto remoto. No se usaron credenciales reales ni datos bancarios. |
| Frontend web | PASS parcial | App React/TypeScript en `web/` para registro/ingreso/recuperación, espacios, cuentas, obligaciones, cuotas, operaciones, pagos, aplicación posterior, reversiones sin aplicar, traslados y actividad. No se probó contra un proyecto remoto del propietario. |
| Aislamiento de llamadas heredadas Android | PASS parcial | La edición full niega operaciones en el transporte compartido y elimina INTERNET, componentes/permisos de email polling; Lite conserva el upstream. Prueba nueva escrita pero NOT RUN; manifiesto fusionado y comportamiento físico no verificados. |
| APIs HTTP/PostgREST local | PASS | Suite ejecutada contra Supabase local y usuarios sintéticos; cubre auth, permisos y flujos indicados arriba. |
| Supabase remoto del propietario / Android conectado a backend propio | BLOCKED | No se vinculó ni configuró un proyecto Supabase del usuario ni se incluyó URL/clave ficticia en cliente. |
| Publicación | NOT RUN | No hubo push, release, GitHub Actions ni despliegue. |

## Implementado en esta iteración local

- Migración `20261208000600_workspace_access.sql`: invitaciones de un solo uso con token aleatorio; sólo se persiste hash SHA-256, el correo debe coincidir con la cuenta autenticada y verificada, vencimiento máximo 30 días, roles acotados, espacios personales privados y auditoría. Se deshabilitó el alta directa heredada por UUID.
- Migración `20261208000700_operation_registry.sql`: registro comercial de operaciones separado de obligaciones; incluye pedido sin obligación, datos de importe/moneda/dirección/estado, idempotencia con conflicto ante reintento de payload distinto, lectura paginada y RPC de creación de obligación idempotente. No se fabricaron atributos para operaciones históricas.
- Migración `20261208000800_workspace_access_directory.sql`: RPCs protegidos para que owner/admin consulten miembros e invitaciones sin exponer token; `joined_at` permanece NULL para datos históricos desconocidos y recibe timestamp sólo para altas nuevas.
- Migración `20261208000900_counterparties.sql`: catálogo por espacio con creación idempotente, baja lógica auditable, acceso por rol y bloqueo en base de datos de nuevas operaciones asociadas a terceros inactivos; el historial no se elimina.
- Se agregaron smoke tests para invitaciones, privacidad, vencimiento, revocación/roles, registro de operaciones, reintentos/conflictos e aislamiento entre espacios. Se adaptaron las suites existentes al flujo de invitación seguro.
- La web permite recuperar contraseña, crear espacios adicionales, invitar/gestionar miembros, aceptar códigos de invitación completos y consultar/registrar operaciones sin crear automáticamente movimientos u obligaciones. El token de invitación se muestra una vez y el código incluye ID + secreto para que el invitado pueda aceptarlo.
- Se agregó UI de terceros para alta/desactivación y asociación opcional a operaciones. Desactivar conserva el registro referenciado y no habilita su uso en operaciones nuevas.
- Migración `20261208001000_categories.sql`: categorías de ingreso/egreso/ambas por espacio; sólo roles operativos permitidos pueden crear, owner/admin desactivan; bajas auditadas y no destructivas. Operaciones, obligaciones y movimientos admiten clasificación opcional, con validación de espacio, categoría activa y dirección en backend. Se preservan reintentos idempotentes históricos sin categoría y los cálculos de reversos.
- La web lista, crea y desactiva categorías; ofrece selección filtrada por dirección en operación, obligación y movimiento y muestra la clasificación sin alterar datos históricos. La suite local de categorías cubre alcance de espacio, permisos, dirección, idempotencia, conflictos, baja lógica e historial.
- Durante la validación se detectó que la primera versión de la consulta de saldos omitía los reversos parciales; se restauró el cálculo de `allocation_reversal` y el cálculo de saldo no aplicado con `payment_reversal` antes de aceptar la migración. El smoke test de reversión PASS volvió a cubrir este caso.
- Migración `20261208001100_budgets.sql`: presupuestos mensuales de egresos por categoría/moneda, creación idempotente, edición auditada y lectura sólo para owner/admin. El gasto real se calcula a partir de pagos de egreso categorizados del mes local America/Bogota, netos de reversos; no incorpora obligaciones no pagadas ni estimaciones.
- La web agrega una vista protegida de presupuestos para crear límites mensuales y revisar gasto real/restante; el backend vuelve a aplicar los permisos y evita más de un presupuesto por categoría, mes y moneda.
- `budgets_smoke.sql` comprueba límites/periodos, clasificación de egreso, idempotencia y conflicto, gasto real mensual, efecto de reverso, edición, auditoría y separación por espacio. La validación acumulada más reciente se resume en la tabla de gates.
- Migración `20261208001200_readonly_audit.sql`: habilita eventos de auditoría sólo para owner/admin/verifier mediante RLS y RPC paginado de lectura; IDs se devuelven como texto para mantener exactitud del cursor bigint. Los roles operativos no reciben acceso y la vista no muestra importes ni secretos.
- La web ofrece una vista de auditoría paginada para owner/admin y un modo exclusivamente de lectura para verifier, sin formularios financieros, aceptación de invitaciones ni alta de espacios. La suite SQL valida permisos, RLS, cursor/limite y ausencia de grants de escritura; el componente web tiene pruebas de solo lectura y paginación.
- Migración `20261208001300_account_opening_balances.sql`: saldos calculados desde apertura explícita e inmutable y el subledger; cuentas heredadas sin apertura muestran pendiente, nunca un cero inventado. Los ajustes requieren motivo, idempotencia, auditoría y contrapartida de patrimonio, con permisos owner/admin y lectura filtrada por cuenta.
- La web permite registrar el saldo real inicial una sola vez, con confirmación y fecha, y luego asientos compensatorios auditables. Los valores se identifican como no confirmados por el banco y no se suman entre monedas.
- `account_balances_smoke.sql` cubre apertura cero, pagos, reversos, traslados, ajustes positivos/negativos, idempotencia, conflictos, restricciones de fecha, balance del subledger, auditoría y permisos.
- Migración `20261208001400_installment_schedules.sql`: cronograma único e inmutable por obligación; valida cuotas positivas, fechas no decrecientes y suma exacta de la obligación. Owner/admin lo crea idempotentemente; lectores operativos autorizados consultan. Lo pagado, saldo y estado por cuota se derivan de asignaciones netas de reversiones, ordenadas por fecha del pago e ID, sin duplicar movimientos.
- `installment_schedules_smoke.sql` cubre pago parcial/completo, reversiones que reabren cuotas, importes/fechas inválidos, idempotencia/conflicto, roles, aislamiento y metadatos de obligaciones por pagar.
- Migración `20261208001500_financial_temporal_integrity.sql` impide que la reversión de asignaciones supere la reversión del pago y rechaza pagos/traslados anteriores al instante de apertura, validando ambas cuentas del traslado. Eventos exactamente en la apertura se permiten.
- Migración `20261208001600_monetary_text_outputs.sql` cambia a cadenas decimales exactas los importes de las siete RPC de lectura financiera; la web conserva valores y agregados con `BigInt`, evitando el redondeo silencioso de `JSON.parse` sobre `Number.MAX_SAFE_INTEGER`.
- `monetary_precision_smoke.sql` comprueba que un agregado de `9007199254740993` y los importes de cuentas, operaciones, obligaciones, pagos, apuntes, presupuestos y cuotas viajan como cadenas decimales exactas.
- `postgrest_smoke.ps1` valida el host local y puerto configurado, crea usuarios sintéticos `.invalid`, realiza sign-in por GoTrue y prueba APIs PostgREST como owner/cashier/outsider. Añade prueba HTTP real de saldo `9007199254740993`; no muestra ni persiste claves/tokens.
- Migración `20261208001700_payment_advances.sql`: permite clasificar un pago previamente registrado y no aplicado como anticipo asociado a tercero y dirección futura; no crea pago/operación/obligación ni apunte nuevo. Registro idempotente, auditoría append-only, lectura restringida por cuenta y validación al aplicar contra tercero activo y dirección compatibles. Reversiones y asignaciones reducen el saldo disponible sin duplicar fondos; importes devueltos como texto decimal exacto.
- La web permite a owner/admin formalizar un pago ya recibido/entregado y consultar anticipos; el sentido receivable/payable se deriva del movimiento original y no se presenta como verificación bancaria.
- `payment_advances_smoke.sql` valida idempotencia, aislamiento, permisos, saldo exacto, aplicación parcial/total, reversos, coherencia con saldo no aplicado, tercero/dirección, contraparte inactiva e inmutabilidad. `postgrest_smoke.ps1` comprueba además las RPCs nuevas a través del HTTP local.
- Verificación acumulada local: 15 suites SQL pasaron tras reset aislado, lint sin errores, 22 comprobaciones PostgREST locales PASS, y Vitest (7 archivos/32 pruebas) y TypeScript PASS. No se ejecutó build ni deploy.

- Migración `backend/supabase/migrations/20261208000400_internal_transfers.sql`: traslado atómico entre cuentas activas del mismo espacio y moneda; requiere permiso de escritura en origen y destino; restringe cuentas de clearing de tarjeta; guarda evento idempotente y append-only.
- `envax.account_posting` registra dos apuntes equilibrados por traslado (débito destino / crédito origen). La transferencia no crea pago ni salda obligación. `public.envax_list_account_postings` expone lectura autorizada.
- `web/` incorpora vista para traslados entre cuentas, conectada a `envax_record_internal_transfer`; la UI previene cuentas iguales, inactivas, no autorizadas, de distinta moneda o clearing de tarjeta. El backend vuelve a validar todas las condiciones.
- `web/` permite revertir todo o parte del saldo todavía sin aplicar mediante `envax_reverse_payment`, con motivo obligatorio e idempotencia; no expone reversión de pagos ya aplicados desde esta pantalla. Migración 005 tiene smoke tests locales para reversión parcial/total e historial inmutable.
- Test SQL cubre equilibrio, no creación de pago, obligación intacta, permiso de ambas cuentas, idempotencia, conflicto de payload, moneda distinta, misma cuenta y revocación de lectura.
- Se corrigieron los arreglos vacíos de IDs en migraciones 002 y 003 para eliminar advertencias del linter.
- `backend/supabase/config.toml` y `backend/tests/run-local.ps1` permiten ejecutar las migraciones y smoke tests sólo sobre el contenedor local exacto, en puertos separados del entorno ERP existente.

## No declarar terminado

- Reversiones de pagos/asignaciones, cuotas y anticipos tienen smoke tests locales PASS; faltan pruebas de concurrencia y de integración contra un proyecto remoto propio. Devoluciones de clientes/proveedores siguen pendientes.
- El subledger no es libro mayor general; aún no hay cálculo de saldo disponible ni bloqueo de sobregiro para traslados.
- Presupuestos limitados a seguimiento de egresos efectivamente registrados y clasificados; no hay reglas de prorrateo, previsión de gastos ni importes de otros datos no contabilizados.
- La UI incluye autenticación, espacios, invitaciones/roles, aceptación de códigos, operaciones, cuotas, terceros, categorías, presupuestos, auditoría y saldos exactos; falta prueba HTTP contra proyecto remoto y correo de invitaciones (el código se comparte fuera de banda), además de cobertura completa de permisos. También faltan evidencias/fotos/firmas, OCR, conciliación, despacho, domicilios, nómina, reportes, PWA y sincronización multidispositivo.
- Las RPCs/RLS y varios flujos HTTP se probaron sólo en la instancia local; faltan concurrencia real, backend remoto del propietario y revisión independiente previa a despliegue.
- Bancolombia y Daviplata no están integrados; avisos no equivalen a fondos confirmados.
- No se revisó ni publicó el estado global de GitHub Actions; `main` no fue tocada.

## Próxima entrega recomendada

1. Cuando el usuario configure su proyecto Supabase, repetir allí de forma autorizada los flujos cubiertos por `postgrest_smoke.ps1`; hasta entonces mantener la evidencia únicamente local.
2. Ejecutar `testFullUnitTest` y `testLiteUnitTest` cuando la política de cambios permita correr pruebas Gradle; revisar manifiestos fusionados de ambos sabores.
3. Seguir el bloque financiero con los módulos pendientes: devoluciones, evidencias, aprobaciones, reportes y sincronización.
4. Ejecutar QA físico, revisión de seguridad por rol/cuenta y compilar APK únicamente respetando los gates del repositorio.
