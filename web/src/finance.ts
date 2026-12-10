export type MinorAmount = string;
export type Workspace = { id: string; name: string; kind: 'personal' | 'business' | 'family'; role: string };
export type Account = { id: string; label: string; kind: string; currency: string; active: boolean; can_record: boolean };
export type Obligation = { id: string; direction: string; currency: string; amount_minor: MinorAmount; paid_minor: MinorAmount; balance_minor: MinorAmount; payment_status: string; due_date: string | null; category_id: string | null };
export type InstallmentDraft = { due_date: string; amount: string };
export type InstallmentScheduleRow = {
  schedule_id: string; obligation_id: string; direction: string; reference: string | null; currency: string;
  installment_number: number; due_date: string; amount_minor: MinorAmount; paid_minor: MinorAmount;
  balance_minor: MinorAmount; status: string; created_at: string;
};
export type Payment = { id: string; account_id: string; direction: 'in' | 'out'; method: string; amount_minor: MinorAmount; currency: string; occurred_at: string; unapplied_minor: MinorAmount | null; category_id: string | null };
export type PaymentAdvance = { advance_id: string; payment_id: string; counterparty_id: string; counterparty_name: string; target_direction: 'receivable' | 'payable' | string; currency: string; amount_minor: MinorAmount; remaining_minor: MinorAmount; status: string; created_at: string };
export type Posting = { movement_id: string; movement_type: string; ledger_account: string; account_id: string | null; currency: string; debit_minor: MinorAmount; credit_minor: MinorAmount; occurred_at: string };
export type Operation = { id: string; kind: string; amount_minor: MinorAmount | null; currency: string | null; direction: string | null; condition: string; external_ref: string | null; counterparty_id: string | null; category_id: string | null; status: string | null; created_by: string; created_at: string };
export type Counterparty = { counterparty_id: string; name: string; kind: string; active: boolean; created_at: string | null };
export type Category = { category_id: string; name: string; direction: 'income' | 'expense' | 'both'; active: boolean; created_at: string | null };
export type Budget = { budget_id: string; category_id: string; category_name: string; month_start: string; currency: string; limit_minor: MinorAmount; actual_minor: MinorAmount; remaining_minor: MinorAmount; created_at: string; updated_at: string };
export type AuditEvent = { event_id: string; actor_id: string; action: string; entity_id: string; created_at: string };
export type AccountBalance = { account_id: string; label: string; kind: string; currency: string; initialized: boolean; opening_minor: MinorAmount | null; balance_minor: MinorAmount | null; as_of: string };

const POSTGRES_BIGINT_MAX = 9223372036854775807n;
const POSTGRES_BIGINT_MIN = -9223372036854775808n;
const MAX_SAFE_JSON_INTEGER = 9007199254740991n;

export function categoriesForFlow(categories: Category[], flow: 'income' | 'expense'): Category[] {
  return categories.filter((category) => category.active && (category.direction === 'both' || category.direction === flow));
}

export function counterpartyKindLabel(kind: string): string {
  const labels: Record<string, string> = { customer: 'Cliente', supplier: 'Proveedor', employee: 'Empleado', courier: 'Domiciliario', personal: 'Personal', other: 'Otro' };
  return labels[kind] ?? 'Otro';
}

export function categoryDirectionLabel(direction: string): string {
  const labels: Record<string, string> = { income: 'Ingresos', expense: 'Egresos', both: 'Ambos' };
  return labels[direction] ?? 'Sin clasificar';
}

export function budgetUsagePercent(budget: Pick<Budget, 'limit_minor' | 'actual_minor'>): number {
  const limit = parseMoneyInteger(budget.limit_minor);
  const actual = parseMoneyInteger(budget.actual_minor);
  if (limit === null || actual === null || limit <= 0n || actual <= 0n) return 0;
  const roundedPercent = (actual * 100n + limit / 2n) / limit;
  if (roundedPercent >= 100n) return 100;
  // This is the only conversion to number: the integer ratio is already bounded to 0..99.
  return Number(roundedPercent);
}

export function parseWholeAmount(input: string): bigint | null {
  const amount = parseNonNegativeWholeAmount(input);
  return amount !== null && amount > 0n ? amount : null;
}

export function parseInstallmentAmount(input: string): bigint | null {
  const amount = parseWholeAmount(input);
  return amount !== null && amount <= MAX_SAFE_JSON_INTEGER ? amount : null;
}

export function installmentScheduleTotal(installments: InstallmentDraft[]): bigint | null {
  let total = 0n;
  for (const installment of installments) {
    const amount = parseInstallmentAmount(installment.amount);
    if (amount === null) return null;
    total += amount;
  }
  return total;
}

export function isValidIsoDate(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const [year, month, day] = value.split('-').map(Number);
  const parsed = new Date(Date.UTC(year, month - 1, day));
  return parsed.getUTCFullYear() === year && parsed.getUTCMonth() === month - 1 && parsed.getUTCDate() === day;
}

export function installmentScheduleError(faceAmount: MinorAmount, installments: InstallmentDraft[], today: string): string | null {
  if (!Array.isArray(installments) || installments.length === 0) return 'NO_INSTALLMENTS';
  const faceValue = parseMoneyInteger(faceAmount);
  if (faceValue === null || faceValue <= 0n || !isValidIsoDate(today)) return 'INVALID_AMOUNT';
  for (const installment of installments) {
    if (parseInstallmentAmount(installment.amount) === null) return 'INVALID_AMOUNT';
    if (!isValidIsoDate(installment.due_date) || installment.due_date < today) return 'INVALID_DATE';
  }
  const total = installmentScheduleTotal(installments);
  if (total === null) return 'INVALID_AMOUNT';
  return total === faceValue ? null : 'TOTAL_MISMATCH';
}

export function parseNonNegativeWholeAmount(input: string): bigint | null {
  const normalized = input.trim().replace(/\s/g, '');
  if (!/^(?:\d+|\d{1,3}(?:\.\d{3})+)$/.test(normalized)) return null;
  const digits = normalized.replace(/\./g, '');
  try {
    const amount = BigInt(digits);
    return amount <= POSTGRES_BIGINT_MAX ? amount : null;
  } catch {
    return null;
  }
}

export function parseSignedWholeAmount(input: string): bigint | null {
  const value = input.trim();
  const negative = value.startsWith('-');
  const positive = value.startsWith('+');
  const amount = parseNonNegativeWholeAmount((negative || positive) ? value.slice(1) : value);
  if (amount === null || amount === 0n) return null;
  if (negative) return -amount >= POSTGRES_BIGINT_MIN ? -amount : null;
  return amount;
}

export function parseMoneyInteger(value: string | null): bigint | null {
  if (value === null || !/^-?\d+$/.test(value)) return null;
  try {
    // Read aggregates may be NUMERIC and exceed bigint even though each stored movement is bigint.
    return BigInt(value);
  } catch {
    return null;
  }
}

export function sumMoney(values: readonly string[]): bigint {
  return values.reduce((sum, value) => sum + (parseMoneyInteger(value) ?? 0n), 0n);
}

export function formatMoneyTotals(entries: readonly { currency: string; amount_minor: string }[]): string {
  const totals = new Map<string, bigint>();
  for (const entry of entries) totals.set(entry.currency, (totals.get(entry.currency) ?? 0n) + (parseMoneyInteger(entry.amount_minor) ?? 0n));
  return [...totals.entries()].sort(([left], [right]) => left.localeCompare(right))
    .map(([currency, amount]) => formatCurrency(amount, currency)).join(' · ') || formatCurrency(0n, 'COP');
}

export function toSafeJsonInteger(amount: bigint): number | null {
  if (amount < 0n || amount > MAX_SAFE_JSON_INTEGER) return null;
  // JSON RPC currently requires a numeric token; parseInt is exact inside the checked safe range.
  return parseInt(amount.toString(), 10);
}

export function formatCop(amount: string | bigint): string {
  return formatCurrency(amount, 'COP');
}

export function formatCurrency(amount: string | bigint, currency: string): string {
  const exact = typeof amount === 'bigint' ? amount : BigInt(amount);
  return new Intl.NumberFormat('es-CO', { style: 'currency', currency, currencyDisplay: 'code', maximumFractionDigits: 0 }).format(exact);
}

export function paymentStatus(status: string): string {
  return ({ pending: 'Pendiente', partial: 'Pago parcial', paid: 'Pagada' } as Record<string, string>)[status] ?? 'Estado desconocido';
}

export function canTransferBetween(source: Account, destination: Account): boolean {
  return source.id !== destination.id
    && source.active && destination.active
    && source.can_record && destination.can_record
    && source.currency === destination.currency
    && source.kind !== 'card_clearing' && destination.kind !== 'card_clearing';
}

export function canReverseUnappliedAmount(amountMinor: bigint | null, unappliedMinor: string | null): boolean {
  const unapplied = parseMoneyInteger(unappliedMinor);
  return amountMinor !== null && amountMinor > 0n && unapplied !== null && unapplied >= amountMinor;
}

export function eligibleAdvancePayments(payments: readonly Payment[]): Payment[] {
  return payments.filter((payment) => {
    const unapplied = parseMoneyInteger(payment.unapplied_minor);
    return unapplied !== null && unapplied > 0n;
  });
}

export function advanceTargetDirection(paymentDirection: 'in' | 'out'): 'receivable' | 'payable' {
  return paymentDirection === 'in' ? 'receivable' : 'payable';
}

export function operationKindLabel(kind: string): string {
  return ({ sale: 'Venta', purchase: 'Compra', expense: 'Gasto', service: 'Servicio', refund: 'Devolución', loan: 'Préstamo', other: 'Otra operación', order: 'Pedido' } as Record<string, string>)[kind] ?? 'Operación';
}
