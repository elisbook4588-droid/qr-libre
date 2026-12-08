# ENVAX Pay — arquitectura y alcance ampliado

## Principios
Cero costos adicionales obligatorios. Android Kotlin/Compose derivado de QR Libre, voz offline, almacenamiento SQLite/Room local, API opcional y backend configurable. Una instancia compartida multi-tenant (PostgreSQL/Supabase Free si sus cuotas lo permiten) o instancia propia; modo local no depende de nube. No habilitar billing. No Google Play, GitHub Actions, Cloudflare Actions, Docker obligatorio, APIs bancarias pagas, credenciales bancarias ni servidores pagos. Datos bancarios y evidencias privados, nunca en Git.

## Núcleo universal
Separar operación, obligación, movimiento monetario, aplicación de pago, evidencia y conciliación. Crédito es condición de pago, no medio. Entidades:
- workspace, member, role, permission, account, cash_session, authorized_device, counterparty.
- operation (sale/purchase/expense/refund/loan/order/etc.), obligation (receivable/payable, amount, currency, due_date), payment (direction, method, amount, account, timestamp, idempotency_key), allocation (payment_id, obligation_id, amount).
- bank_notice (source provenance, captured_at, parsed fields, dedupe fingerprint), receipt_claim, evidence (private blob metadata, hash, access policy), reconciliation (match confidence, status, reviewer), dispatch_authorization, voucher, signature_evidence, audit_event, sync_outbox.
- Dinero en unidades menores enteras; no floats. Ledger de doble partida para movimientos monetarios, reversión auditable en vez de borrar. Separar pagos pendientes de los registrados; estados derivados de asignaciones efectivas. Concurrencia y restricciones transaccionales: no aplicar dos veces un pago, no exceder el saldo disponible, no cruzar espacios.
- Contado, crédito, abonos, cuotas, pago mixto, anticipos, pagos múltiples por obligación, un pago para varias obligaciones, devoluciones, saldo a favor, compensaciones autorizadas y traslados internos. No registrar abonos a proveedores como compras nuevas. No inflar ingresos/gastos por traslado propio.

## Flujo comercial prioritario
1. Cajero captura comprobante o introduce datos mínimos. El receptor autorizado recibe notificación bancaria; filtra origen antes de sincronizar.
2. Comparar cuenta receptora, importe, moneda, ventana temporal y referencia cuando exista. Ambas evidencias pueden llegar en cualquier orden. Múltiples candidatos, reversión, ausencia de origen fiable o importe ambiguo => revisión, sin autorización automática de despacho.
3. Si se cumplen las reglas de riesgo, habilitar despacho según política del negocio. Aviso cotejado no es certificación bancaria. Anunciar aviso detectado, no afirmar confirmación oficial.
4. Después del despacho, fotografiar factura A2/A7/A8, OCR local y revisión; enlazar una o varias facturas al pago sin duplicar movimiento. Bandeja de conciliación pendiente. Extracto bancario posterior para cierre definitivo.
5. Recibir/entregar dinero: formulario corto con concepto, cuenta, medio y beneficiario. Comprobante digital con consecutivo, monto, fecha, operador, referencia, soporte y firma manuscrita del receptor cuando corresponde; PDF/térmica opcional. Firma capturada no equivale automáticamente a firma digital certificada.
6. Domicilios: pedido, cliente, transportador, costo real, cobro de envío, pago anticipado/contraentrega/crédito, efectivo en custodia, anticipo y liquidación. Separar recaudo, honorarios, deuda y entrega a caja.
7. Proveedores: factura de compra, deuda, vencimiento, pagos parciales, asignación manual o sugerida por antigüedad; actualizar saldo sin duplicar gasto.

## Acceso y privacidad
Espacios personales, familiares y negocios separados. Una cuenta puede estar asociada a varios espacios mediante autorización explícita; movimientos privados jamás visibles por defecto a empleados. Owner, admin, cashier, seller, verifier, accountant, collector, announcer; alcance por cuenta/sede/espacio. Auth, MFA disponible, invitaciones, revocación de dispositivos, tokens de corta vida, storage privado, RLS y pruebas de aislamiento. No confiar en claims del cliente sin validación del servidor. Android Keystore para secretos locales. No almacenar OTP, PIN de banco ni notificaciones irrelevantes. Exportación/retención configurable y copias cifradas.
 
## Sincronización y costos
Outbox local persistente, idempotencia servidor, reintentos/backoff, auditoría, estado offline visible. El anuncio local no espera red. Confirmación remota no se inventa si no hay conectividad. Supabase Auth/PostgreSQL/RLS/Realtime y storage privado opcionales, PWA React/TS después del núcleo. Comprimir evidencia y cuotas duras, exportar antes de archivar; detener subidas al límite en vez de generar cobros. El plan gratuito no es ilimitado. No comprometerse a un SLA de nube gratis.

## Integraciones y etapas
Fase A: estabilizar Android/voz y seguridad. B: auth, espacios, cuentas y dispositivos. C: sync y recepción remota. D: validación antes de despacho, conciliación posterior y OCR. E: motor de pagos y obligaciones, comprobantes, domicilios/proveedores. F: finanzas personales, categorías, presupuestos, reportes y arqueo. G: API autorizada para ERP/POS/ArkeoCaja/OMS/MCP. H: firma, QA y publicación.
ERP conserva autoridad sobre facturas/operaciones; ENVAX Pay sobre pagos/evidencias. Identificadores y eventos idempotentes; no duplicar libros.
