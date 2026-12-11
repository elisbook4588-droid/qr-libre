# Núcleo financiero — incrementos 01–20 y piloto P0
Backend PostgreSQL/Supabase: migraciones 001–020, RPCs públicas autenticadas, tablas `envax` con RLS y permisos mínimos. El piloto P0 agrega observaciones de notificaciones, candidatos, evidencias y revisión de conciliación; todavía no confirma liquidación bancaria ni publica dinero. Los importes son unidades menores (COP: $500.000 = 50.000.000 centavos); no usar floats. El proyecto upstream permanece intacto en `main`.

## Qué cubre este incremento
- Creación de espacios personal, empresa y familia; propietario y miembros existentes; cuenta con permisos explícitos por persona. Espacios personales no admiten miembros por esta API.
- Obligaciones de compra, venta y gasto; condición contado, crédito o anticipado; estados pendiente/parcial/pagado derivados.
- Pago manual in/out, efectivo/transferencia/tarjeta/cheque/otro; varios pagos a una obligación (incluidos medios mixtos) y un pago a varias obligaciones.
- Asignación inicial atómica; reintento idempotente por clave y payload; límites de importe, moneda, dirección, espacio y cuenta; sublibro monetario de dos apuntes contra cuenta puente, NO contabilidad general.
- Los pagos sin aplicar representan importe pendiente de clasificar y pueden aplicarse después mediante RPC idempotente. Las asignaciones registran esa aplicación; reversiones, anticipos y cronogramas conservan historial auditable. No se pueden borrar o editar registros mediante el cliente.
- Traslados internos entre cuentas activas de igual moneda, con permiso de registro en ambas cuentas e idempotencia; generan dos apuntes equilibrados en `envax.account_posting`, no crean pagos ni liquidan obligaciones.
- Pago registrado manualmente NO es transferencia verificada, no concede despacho. No envía dinero ni accede a bancos. No importar como confirmación de recepción.

## Validación local
La configuración `supabase/config.toml` usa el proyecto aislado `envax-pay-local` y puertos 55420–55429 para no interferir con otros proyectos locales. La evidencia histórica local cubre las migraciones 001–017; las migraciones 018–020 contienen el contrato del piloto P0 y requieren repetir lint/smoke tests en una instancia PostgreSQL/Supabase disponible. Las identidades de prueba usan dominios `.invalid` y sólo viven en la base desechable local.

Con Docker ya iniciado, el ciclo local es:
```powershell
supabase start --workdir backend --exclude studio,edge-runtime,logflare,vector,imgproxy,storage-api,realtime,kong,postgrest,postgres-meta,mailpit,supavisor
supabase db reset --workdir backend --local --yes
./backend/tests/run-local.ps1
supabase db lint --workdir backend --local --fail-on error
```
El runner valida el nombre exacto del contenedor local antes de ejecutar SQL. Nunca apunta a una base remota. No vincular un proyecto productivo ni usar datos reales en estas pruebas.

Antes de desplegar, agregar pruebas concurrentes y de privilegios PostgREST, revisar los grants por defecto del proyecto destino y validar RLS por espacio/cuenta. No exponer `envax` como schema de API; las RPCs públicas son la interfaz inicial.

## Próximos incrementos obligatorios
1. Pruebas de concurrencia e integración remota para reversiones, anticipos, cuotas y conciliación; el contrato P0 ya está en las migraciones 018–020.
2. Validación física Android, almacenamiento privado remoto y asociación posterior de factura; una notificación no equivale a fondos confirmados.
3. Comprobantes y firmas, caja, domicilios, CxP/CxC, tesorería, finanzas personales y reportes.
4. Android local-first, sincronización/outbox, PWA con Auth y permisos reales; pruebas E2E y publicación.

Las cuentas se mantienen por workspace; compartir la misma cuenta física entre espacios requiere otro modelo de vínculo y privacidad, no se implementó aún. Las obligaciones son visibles a roles operativos del mismo espacio según política inicial; refinar por sede, cliente y permisos de negocio. No afirmar disponibilidad de saldo real. No habilitar billing ni CI.

## Incrementos verificados
- **01:** espacios, cuentas, obligaciones, pagos manuales y asignación inicial.
- **02:** migración 003 para aplicación posterior, lectura y revocación. Detalle: `INCREMENTO-02.md`.
- **03:** migración 004 para traslados internos, ledger de apuntes de cuenta y registro/lectura por RPC.

