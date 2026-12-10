import { createClient, type SupabaseClient } from '@supabase/supabase-js';

const url = import.meta.env.VITE_SUPABASE_URL?.trim();
const publicKey = import.meta.env.VITE_SUPABASE_ANON_KEY?.trim();

export const configReady = Boolean(url && publicKey);
export const supabase: SupabaseClient | null = configReady
  ? createClient(url!, publicKey!, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
    })
  : null;

export function describeError(error: unknown): string {
  const raw = error && typeof error === 'object' && 'message' in error
    ? String((error as { message: unknown }).message)
    : '';
  const code = raw.toUpperCase();
  const known: Record<string, string> = {
    AUTH_REQUIRED: 'Iniciá sesión para continuar.',
    FORBIDDEN: 'Tu usuario no tiene permiso para esta acción.',
    INVALID_PAYMENT: 'Revisá los datos del pago e intentá de nuevo.',
    INVALID_ALLOCATIONS: 'La distribución del pago no es válida.',
    OBLIGATION_OVERPAYMENT: 'El abono supera el saldo pendiente.',
    PAYMENT_OVERALLOCATION: 'La suma aplicada supera el pago.',
    OBLIGATION_MISMATCH: 'La obligación no coincide con la moneda o dirección del pago.',
    ACCOUNT_OR_CURRENCY_MISMATCH: 'La cuenta no está activa o la moneda no coincide.',
    INVALID_OPENING_BALANCE: 'Revisá el monto y la fecha del saldo inicial.',
    OPENING_BALANCE_EXISTS: 'Esta cuenta ya tiene un saldo inicial registrado.',
    OPENING_AFTER_ACTIVITY: 'La fecha del saldo inicial debe ser anterior a los movimientos existentes.',
    INVALID_ACCOUNT_ADJUSTMENT: 'Revisá el monto, motivo y fecha del ajuste.',
    OPENING_BALANCE_REQUIRED: 'Primero inicializá el saldo de esta cuenta.',
    ADJUSTMENT_BEFORE_OPENING: 'El ajuste no puede tener fecha anterior al saldo inicial.',
    IDEMPOTENCY_CONFLICT: 'La operación ya existe con otros datos. Actualizá la pantalla.',
    DIRECTION_MISMATCH: 'El tipo de operación no coincide con la obligación.',
    PAYMENT_ADVANCE_NO_UNAPPLIED_BALANCE: 'El movimiento ya no tiene saldo positivo sin aplicar. Actualizá la lista y elegí otro movimiento.',
    PAYMENT_ADVANCE_HAS_NET_ALLOCATIONS: 'Este movimiento ya tiene asignaciones activas; el backend no permite formalizarlo como anticipo.',
    PAYMENT_ADVANCE_EXISTS: 'Este movimiento ya fue formalizado como anticipo.',
    PAYMENT_ADVANCE_COUNTERPARTY_MISMATCH: 'La obligación futura debe usar el mismo tercero asociado al anticipo.',
    PAYMENT_ADVANCE_DIRECTION_MISMATCH: 'La obligación futura no coincide con la dirección derivada del pago original.',
    PAYMENT_ADVANCE_COUNTERPARTY_INACTIVE: 'El tercero del anticipo está inactivo y no se puede asociar a una obligación.',
  };
  for (const needle of Object.keys(known).sort((left, right) => right.length - left.length)) {
    if (code.includes(needle)) return known[needle];
  }
  if (/invalid login credentials/i.test(raw)) return 'Correo o contraseña incorrectos.';
  if (/email not confirmed/i.test(raw)) return 'Confirmá tu correo antes de ingresar.';
  if (/duplicate key|already registered/i.test(raw)) return 'Ese correo ya tiene una cuenta.';
  if (/failed to fetch|network/i.test(raw)) return 'No se pudo conectar. Revisá tu conexión y configuración.';
  return 'No se pudo completar la acción. Revisá los datos o volvé a intentar.';
}
