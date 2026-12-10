import { describe, expect, it } from 'vitest';
import { describeError } from './backend';
import { advanceTargetDirection, budgetUsagePercent, canReverseUnappliedAmount, canTransferBetween, categoriesForFlow, categoryDirectionLabel, counterpartyKindLabel, eligibleAdvancePayments, formatCop, formatCurrency, formatMoneyTotals, installmentScheduleError, installmentScheduleTotal, operationKindLabel, parseInstallmentAmount, parseNonNegativeWholeAmount, parseSignedWholeAmount, parseWholeAmount, paymentStatus, sumMoney, toSafeJsonInteger, type Account, type Budget, type Category, type InstallmentDraft, type Payment } from './finance';

describe('financial input helpers', () => {
  it('explains advance API rejections with distinct actionable messages', () => {
    const allocated = describeError({ message: 'PAYMENT_ADVANCE_HAS_NET_ALLOCATIONS' });
    const noBalance = describeError({ message: 'PAYMENT_ADVANCE_NO_UNAPPLIED_BALANCE' });
    const counterparty = describeError({ message: 'PAYMENT_ADVANCE_COUNTERPARTY_MISMATCH' });
    const direction = describeError({ message: 'PAYMENT_ADVANCE_DIRECTION_MISMATCH' });
    expect(allocated).toContain('asignaciones activas');
    expect(noBalance).toContain('saldo positivo sin aplicar');
    expect(counterparty).toContain('mismo tercero');
    expect(direction).toContain('dirección derivada');
    expect(new Set([allocated, noBalance, counterparty, direction]).size).toBe(4);
  });

  it('offers only positive unapplied movements for advance classification and derives target direction', () => {
    const payments: Payment[] = [
      { id: 'received', account_id: 'a', direction: 'in', method: 'transfer', amount_minor: '5000', currency: 'COP', occurred_at: '', unapplied_minor: '5000', category_id: null },
      { id: 'delivered', account_id: 'a', direction: 'out', method: 'cash', amount_minor: '7000', currency: 'COP', occurred_at: '', unapplied_minor: '2000', category_id: null },
      { id: 'allocated', account_id: 'a', direction: 'in', method: 'cash', amount_minor: '1000', currency: 'COP', occurred_at: '', unapplied_minor: '0', category_id: null },
      { id: 'unknown', account_id: 'a', direction: 'in', method: 'cash', amount_minor: '1000', currency: 'COP', occurred_at: '', unapplied_minor: null, category_id: null },
    ];
    expect(eligibleAdvancePayments(payments).map((payment) => payment.id)).toEqual(['received', 'delivered']);
    expect(advanceTargetDirection('in')).toBe('receivable');
    expect(advanceTargetDirection('out')).toBe('payable');
  });

  it('requires valid non-past installment dates and positive safe amounts totaling the obligation face value', () => {
    const installments: InstallmentDraft[] = [
      { due_date: '2026-12-09', amount: '60.000' },
      { due_date: '2027-01-09', amount: '40.000' },
    ];
    expect(parseInstallmentAmount('60.000')).toBe(60000n);
    expect(installmentScheduleTotal(installments)).toBe(100000n);
    expect(installmentScheduleError('100000', installments, '2026-12-08')).toBeNull();
    expect(installmentScheduleError('100001', installments, '2026-12-08')).toBe('TOTAL_MISMATCH');
    expect(installmentScheduleError('100000', [{ ...installments[0], due_date: '2026-12-07' }, installments[1]], '2026-12-08')).toBe('INVALID_DATE');
    expect(installmentScheduleError('100000', [{ ...installments[0], due_date: '2026-02-30' }, installments[1]], '2026-12-08')).toBe('INVALID_DATE');
    expect(installmentScheduleError('100000', [{ ...installments[0], amount: '0' }, installments[1]], '2026-12-08')).toBe('INVALID_AMOUNT');
    expect(installmentScheduleError('100000', [{ ...installments[0], amount: '9007199254740992' }, installments[1]], '2026-12-08')).toBe('INVALID_AMOUNT');
    expect(installmentScheduleTotal([{ due_date: '2026-12-09', amount: '9007199254740991' }, { due_date: '2027-01-09', amount: '1' }])).toBe(9007199254740992n);
    expect(installmentScheduleError('100000', [], '2026-12-08')).toBe('NO_INSTALLMENTS');
  });

  it('accepts positive whole COP amounts and rejects unsafe or malformed values', () => {
    expect(parseWholeAmount('250000')).toBe(250000n);
    expect(parseWholeAmount('250.000')).toBe(250000n);
    expect(parseWholeAmount('2.5.0')).toBeNull();
    expect(parseWholeAmount('0')).toBeNull();
    expect(parseSignedWholeAmount('-2.500')).toBe(-2500n);
    expect(parseSignedWholeAmount('0')).toBeNull();
    expect(parseWholeAmount('-5')).toBeNull();
    expect(parseWholeAmount('12,50')).toBeNull();
    expect(parseWholeAmount('9007199254740992')).toBe(9007199254740992n);
  });

  it('accepts zero only for explicit nonnegative financial fields and formats currencies by ISO code', () => {
    expect(parseNonNegativeWholeAmount('0')).toBe(0n);
    expect(parseNonNegativeWholeAmount('1.000')).toBe(1000n);
    expect(parseWholeAmount('0')).toBeNull();
    expect(formatCurrency('12500', 'USD')).toContain('12.500');
    expect(formatCop('12500')).toContain('12.500');
  });

  it('formats COP without fractional digits', () => {
    expect(formatCop('250000')).toContain('250.000');
    expect(formatCop('0')).toContain('0');
  });

  it('preserves PostgREST decimal strings exactly beyond JavaScript safe integer precision', () => {
    const amount = '9007199254740993';
    expect(parseWholeAmount(amount)).toBe(9007199254740993n);
    expect(formatCop(amount)).toContain('9.007.199.254.740.993');
    expect(sumMoney(['9007199254740991', '2'])).toBe(9007199254740993n);
    expect(sumMoney(['9223372036854775807', '1'])).toBe(9223372036854775808n);
    expect(toSafeJsonInteger(9007199254740991n)).toBe(9007199254740991);
    expect(toSafeJsonInteger(9007199254740993n)).toBeNull();
  });

  it('formats negative account balances exactly and keeps currencies separate', () => {
    expect(formatCurrency('-9007199254740993', 'COP')).toContain('-');
    expect(formatCurrency('-9007199254740993', 'COP')).toContain('9.007.199.254.740.993');
    expect(sumMoney(['100', '-40'])).toBe(60n);
    expect(formatCurrency('12500', 'USD')).not.toBe(formatCurrency('12500', 'COP'));
    expect(formatMoneyTotals([{ currency: 'COP', amount_minor: '12500' }, { currency: 'USD', amount_minor: '2500' }])).toContain('COP');
    expect(formatMoneyTotals([{ currency: 'COP', amount_minor: '12500' }, { currency: 'USD', amount_minor: '2500' }])).toContain('USD');
  });

  it('maps backend obligation states to Spanish labels', () => {
    expect(paymentStatus('pending')).toBe('Pendiente');
    expect(paymentStatus('partial')).toBe('Pago parcial');
    expect(paymentStatus('paid')).toBe('Pagada');
    expect(paymentStatus('unrecognized')).toBe('Estado desconocido');
  });

  it('allows internal transfers only between distinct writable active accounts in the same currency', () => {
    const source: Account = { id: 'a', label: 'Caja', kind: 'cash', currency: 'COP', active: true, can_record: true };
    expect(canTransferBetween(source, { ...source, id: 'b', label: 'Banco', kind: 'bank' })).toBe(true);
    expect(canTransferBetween(source, { ...source, id: 'a' })).toBe(false);
    expect(canTransferBetween(source, { ...source, id: 'b', currency: 'USD' })).toBe(false);
    expect(canTransferBetween(source, { ...source, id: 'b', kind: 'card_clearing' })).toBe(false);
    expect(canTransferBetween(source, { ...source, id: 'b', can_record: false })).toBe(false);
  });

  it('limits an unapplied payment reversal to available unapplied funds', () => {
    expect(canReverseUnappliedAmount(500n, '1000')).toBe(true);
    expect(canReverseUnappliedAmount(1000n, '1000')).toBe(true);
    expect(canReverseUnappliedAmount(1001n, '1000')).toBe(false);
    expect(canReverseUnappliedAmount(0n, '1000')).toBe(false);
    expect(canReverseUnappliedAmount(null, '1000')).toBe(false);
    expect(canReverseUnappliedAmount(1n, null)).toBe(false);
  });

  it('labels operation kinds without translating unknown values as valid business states', () => {
    expect(operationKindLabel('order')).toBe('Pedido');
    expect(operationKindLabel('purchase')).toBe('Compra');
    expect(operationKindLabel('future_kind')).toBe('Operación');
  });

  it('labels third-party kinds in Spanish with a safe fallback', () => {
    expect(counterpartyKindLabel('supplier')).toBe('Proveedor');
    expect(counterpartyKindLabel('employee')).toBe('Empleado');
    expect(counterpartyKindLabel('future_kind')).toBe('Otro');
  });

  it('labels category direction scopes', () => {
    expect(categoryDirectionLabel('income')).toBe('Ingresos');
    expect(categoryDirectionLabel('expense')).toBe('Egresos');
    expect(categoryDirectionLabel('both')).toBe('Ambos');
    expect(categoryDirectionLabel('unknown')).toBe('Sin clasificar');
  });

  it('filters inactive categories and enforces the selected money direction', () => {
    const categories: Category[] = [
      { category_id: 'income', name: 'Ventas', direction: 'income', active: true, created_at: null },
      { category_id: 'expense', name: 'Proveedores', direction: 'expense', active: true, created_at: null },
      { category_id: 'both', name: 'Otros', direction: 'both', active: true, created_at: null },
      { category_id: 'inactive', name: 'Archivada', direction: 'both', active: false, created_at: null },
    ];
    expect(categoriesForFlow(categories, 'income').map((item) => item.category_id)).toEqual(['income', 'both']);
    expect(categoriesForFlow(categories, 'expense').map((item) => item.category_id)).toEqual(['expense', 'both']);
  });

  it('bounds budget usage and safely handles invalid limits', () => {
    const budget: Budget = { budget_id: 'b1', category_id: 'c1', category_name: 'Mercancía', month_start: '2026-12-01', currency: 'COP', limit_minor: '100000', actual_minor: '25000', remaining_minor: '75000', created_at: '', updated_at: '' };
    expect(budgetUsagePercent(budget)).toBe(25);
    expect(budgetUsagePercent({ ...budget, actual_minor: '150000' })).toBe(100);
    expect(budgetUsagePercent({ ...budget, limit_minor: '0' })).toBe(0);
    expect(budgetUsagePercent({ ...budget, limit_minor: '9007199254740993', actual_minor: '4503599627370496' })).toBe(50);
  });
});
