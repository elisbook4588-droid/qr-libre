# ENVAX OS — arquitectura MVP empresarial

Estado: decisión adoptada para el MVP  
Fecha: 2026-12-11  
Ámbito: ENVAX Core, ERP, POS, Pay, Caja, CRM, Inventory, OMS, Finance y Audit

## Decisión

ENVAX ERP, ENVAX Pay y ENVAX CRM se tratarán como módulos de ENVAX OS, no como backends aislados. El MVP utilizará un proyecto Supabase central para el backend compartido y un segundo proyecto remoto de staging únicamente si el propietario lo confirma y existe cuota gratuita disponible.

No se enlazará el checkout a ninguno de los proyectos existentes hasta identificar explícitamente cuál será `ENVAX OS` o crear uno dedicado.

## Regla de autoridad de datos

| Dato | Autoridad |
|---|---|
| Empresas, sucursales, usuarios, roles | `core` |
| Productos, precios, compras, ventas, facturas | `erp` |
| Clientes y atención comercial | `crm` |
| Transferencias observadas, pagos, evidencias y conciliaciones | `pay` |
| Apertura, movimientos y cierre de caja | `cash` |
| Existencias y movimientos de inventario | `inventory` |
| Pedidos, preparación y entrega | `orders` |
| Cartera, gastos y tesorería básica | `finance` |
| Auditoría transversal | `audit` |
| Indicadores derivados | Data Engine, sin autoridad transaccional |

CRM, ERP y POS pueden consultar datos autorizados, pero no duplicar saldos de Pay ni existencias de Inventory.

## Estado de la base actual

Las migraciones existentes 001–020 de ENVAX Pay usan el esquema `envax` y ya contienen workspace, cuentas, obligaciones, pagos, auditoría, dispositivos, observaciones, evidencias y conciliación P0. No se renombrarán ni moverán durante el piloto: hacerlo ahora rompería RPCs, RLS y clientes existentes.

La separación por dominios se adopta como contrato futuro. Las nuevas migraciones de Core/ERP/CRM deberán usar sus esquemas propios y referencias universales hacia Core, sin duplicar las tablas Pay actuales.

## Contratos compartidos mínimos

- `organization_id` / `workspace_id` como límite de seguridad.
- `branch_id` cuando la operación pertenezca a una sucursal.
- `actor_id` para auditoría.
- `operation_id` para vincular venta, compra, pedido y obligación.
- `payment_id` para cada movimiento de dinero.
- `evidence_id` para soportes privados.
- `idempotency_key` en toda escritura repetible.
- Estados append-only y reversos auditables; no borrar movimientos financieros.

## Flujo objetivo del MVP

`ERP/POS venta → operation_id → Pay payment/payment_candidate → Inventory salida → Orders despacho → Cash movimientos → Finance cartera → Pay reconciliation → Cash closing → Audit`

Una transferencia observada no confirma fondos por sí sola. La confirmación operativa exige política de coincidencia, revisión humana cuando corresponda y trazabilidad.

## Orden seguro de implementación

1. Mantener Pay 001–020 funcionando como módulo P0.
2. Definir Core compartido y compatibilidad de identificadores.
3. Agregar ERP/POS e Inventory sin duplicar Pay.
4. Agregar Cash y conectar el cierre de jornada.
5. Agregar CRM básico y consultas autorizadas de cartera.
6. Agregar OMS y completar la jornada comercial integrada.

## Entornos y migraciones

- Local: Docker/Supabase disposable y laboratorio virtual.
- Staging: proyecto Supabase separado, sólo con autorización explícita.
- ENVAX OS: proyecto central elegido por el propietario.
- Producción: no se declara hasta disponer de recuperación, backups, RLS remoto, pruebas físicas y operación HTTPS.

Toda migración nueva debe ser aditiva, reversible cuando sea posible, probada localmente y revisada contra los contratos existentes. Está prohibido resetear o aplicar migraciones al proyecto remoto hasta confirmar su referencia.

## Exclusiones del MVP

Vision, IA avanzada, nómina, contabilidad fiscal avanzada, campañas, fidelización, tienda con pagos, portal B2B avanzado, multimedia, MCP autónomo y optimización avanzada de rutas quedan fuera del criterio de salida.

