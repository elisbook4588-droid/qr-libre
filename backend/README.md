# Núcleo financiero — incremento 01
Backend PostgreSQL/Supabase: migraciones 001 y 002, RPCs públicas con acceso autenticado, tablas envax con RLS y grants de solo lectura. No desplegado. Los importes son unidades menores (COP: 500.000 pesos = 50.000.000 centavos). No usar floats. El proyecto upstream permanece intacto en main.
 
## Qué cubre este incremento
- Creación de espacios personal, empresa y familia; propietario y miembros existentes; cuenta con permisos explícitos por persona. Espacios personales no admiten miembros por esta API.
- Obligaciones de compra, venta y gasto; condición contado, crédito o anticipado; estados pendiente/parcial/pagado derivados.
- Pago manual in/out, efectivo/transferencia/tarjeta/cheque/otro; varios pagos a una obligación (incluidos medios mixtos) y un pago a varias obligaciones.
- Asignación inicial atómica; reintento idempotente por clave y payload; límites de importe, moneda, dirección, espacio y cuenta; sublibro monetario de dos apuntes contra cuenta puente, NO contabilidad general.
- Los pagos sin aplicar representan importe pendiente de clasificar. Todavía no hay RPC de aplicación posterior, reversiones, anticipos formalizados ni traslado entre cuentas. No se pueden borrar o editar registros mediante el cliente.
- Pago registrado manualmente NO es transferencia verificada, no concede despacho. No envía dinero ni accede a bancos. No importar como confirmación de recepción.
 
## Antes de desplegar
Aplicar ambos SQL en entorno Supabase de pruebas con PostgreSQL 15+; ejecutar backend/tests/finance_smoke.sql con tres usuarios de prueba; pruebas adicionales de concurrencia, reintentos, doble pago, RLS, revocación y roles. Revisar privilegios por defecto de la instancia. No exponer schema envax en API hasta revisar políticas; las RPCs public son la interfaz inicial. No se han ejecutado las migraciones ni las pruebas PostgreSQL en este chat. No usar base de datos real.
 
## Próximos incrementos obligatorios
1. RPC de consultas y acceso revocable; invitaciones aceptadas, políticas de egresos, terceros, auditoría de accesos; protección frente a abuso. Probar SQL antes de añadir dependencias.
2. Asignaciones posteriores (incluyendo anticipos), reversión de pagos por contrapartida, traslados atómicos y liquidaciones; grupos de pagos mixtos atómicos, cuotas, apertura de cuenta y conciliación.
3. Dispositivos autorizados, aviso bancario, reclamo de comprobante, cotejo con referencia, evidencia privada, revisión manual, autorización de despacho y asociación posterior de factura.
4. Comprobantes y firmas, caja, domicilios, CxP/CxC, tesorería, finanzas personales y reportes.
5. Android local-first, sincronización/outbox, PWA con Auth y permisos reales; pruebas E2E y publicación.
 
Las cuentas se mantienen por workspace; compartir la misma cuenta física entre espacios requiere otro modelo de vínculo y privacidad, no se implementó aún. Las obligaciones son visibles a roles operativos del mismo espacio según política inicial; refinar por sede, cliente y permisos de negocio. No afirmar disponibilidad de saldo real. No habilitar billing ni CI.

## Actualización incremento 02
La migración 003 añade asignaciones posteriores, lectura por RPC y revocación. Ver INCREMENTO-02.md; los pendientes anteriores sobre esas tres funciones están parcialmente resueltos en código, no verificados en PostgreSQL.
