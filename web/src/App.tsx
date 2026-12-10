import { useCallback, useEffect, useMemo, useState, type FormEvent } from 'react';
import type { Session } from '@supabase/supabase-js';
import { configReady, describeError, supabase } from './backend';
import { PasswordRecovery } from './auth/PasswordRecovery';
import { WorkspaceAccessPanel } from './access/WorkspaceAccessPanel';
import { AuditPanel } from './audit/AuditPanel';
import { VerifyPanel } from './verify/VerifyPanel';
import { parseInvitationCode } from './access/invitationCode';
import { displayName } from './profile';
import { advanceTargetDirection, budgetUsagePercent, canReverseUnappliedAmount, canTransferBetween, categoryDirectionLabel, counterpartyKindLabel, eligibleAdvancePayments, formatCurrency, formatMoneyTotals, installmentScheduleError, installmentScheduleTotal, operationKindLabel, parseInstallmentAmount, parseNonNegativeWholeAmount, parseSignedWholeAmount, parseWholeAmount, paymentStatus, toSafeJsonInteger, type Account, type AccountBalance, type AuditEvent, type Budget, type Category, type Counterparty, type InstallmentDraft, type InstallmentScheduleRow, type Obligation, type Operation, type Payment, type PaymentAdvance, type Posting, type Workspace } from './finance';

type View = 'verify' | 'overview' | 'operations' | 'obligations' | 'installments' | 'payments' | 'advances' | 'accounts' | 'transfers' | 'access' | 'counterparties' | 'categories' | 'budgets' | 'audit';

export default function App() {
  const [session, setSession] = useState<Session | null>(null);
  const [authReady, setAuthReady] = useState(false);
  const [loading, setLoading] = useState(false);
  const [notice, setNotice] = useState('');
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('overview');
  const [workspaces, setWorkspaces] = useState<Workspace[]>([]);
  const [workspaceId, setWorkspaceId] = useState('');
  const [accounts, setAccounts] = useState<Account[]>([]);
  const [accountBalances, setAccountBalances] = useState<AccountBalance[]>([]);
  const [obligations, setObligations] = useState<Obligation[]>([]);
  const [installmentSchedules, setInstallmentSchedules] = useState<InstallmentScheduleRow[]>([]);
  const [installmentScheduleErrorText, setInstallmentScheduleErrorText] = useState('');
  const [installmentDrafts, setInstallmentDrafts] = useState<InstallmentDraft[]>([{ due_date: '', amount: '' }]);
  const [selectedScheduleObligationId, setSelectedScheduleObligationId] = useState('');
  const [payments, setPayments] = useState<Payment[]>([]);
  const [paymentAdvances, setPaymentAdvances] = useState<PaymentAdvance[]>([]);
  const [advancePaymentId, setAdvancePaymentId] = useState('');
  const [postings, setPostings] = useState<Posting[]>([]);
  const [operations, setOperations] = useState<Operation[]>([]);
  const [counterparties, setCounterparties] = useState<Counterparty[]>([]);
  const [categories, setCategories] = useState<Category[]>([]);
  const [budgets, setBudgets] = useState<Budget[]>([]);
  const [auditEvents, setAuditEvents] = useState<AuditEvent[]>([]);
  const [auditHasMore, setAuditHasMore] = useState(false);
  const [authMode, setAuthMode] = useState<'in' | 'up'>('in');
  const [recoveryMode, setRecoveryMode] = useState<'request' | 'update' | null>(null);
  const [creatingWorkspace, setCreatingWorkspace] = useState(false);
  const [obligationDirection, setObligationDirection] = useState('receivable');
  const [operationDirection, setOperationDirection] = useState<'in' | 'out'>('in');
  const [paymentDirection, setPaymentDirection] = useState<'in' | 'out'>('in');
  const [selectedPaymentAccountId, setSelectedPaymentAccountId] = useState('');
  const [invitationCode, setInvitationCode] = useState('');

  const workspace = workspaces.find((item) => item.id === workspaceId);
  const canManageAccess = workspace?.kind !== 'personal' && (workspace?.role === 'owner' || workspace?.role === 'admin');
  const canManageBudgets = workspace?.role === 'owner' || workspace?.role === 'admin';
  const canViewAudit = canManageBudgets || workspace?.role === 'verifier';
  const verifierOnly = workspace?.role === 'verifier';
  const recordableAccounts = accounts.filter((item) => item.active && item.can_record);
  const paymentAccount = recordableAccounts.find((item) => item.id === selectedPaymentAccountId) ?? recordableAccounts[0];
  const openObligations = useMemo(() => obligations.filter((item) => BigInt(item.balance_minor) > 0n), [obligations]);
  const selectedScheduleObligation = openObligations.find((item) => item.id === selectedScheduleObligationId) ?? openObligations[0];
  const advanceEligiblePayments = useMemo(() => eligibleAdvancePayments(payments), [payments]);
  const selectedAdvancePayment = advanceEligiblePayments.find((payment) => payment.id === advancePaymentId) ?? advanceEligiblePayments[0];
  const installmentTotal = installmentScheduleTotal(installmentDrafts);

  useEffect(() => {
    if (!supabase) { setAuthReady(true); return; }
    supabase.auth.getSession().then(({ data }) => { setSession(data.session); setAuthReady(true); });
    const { data } = supabase.auth.onAuthStateChange((event, next) => {
      setSession(next);
      if (event === 'PASSWORD_RECOVERY') setRecoveryMode('update');
    });
    return () => data.subscription.unsubscribe();
  }, []);

  useEffect(() => {
    if (!session || !supabase) { setWorkspaces([]); setWorkspaceId(''); return; }
    void run(async () => {
      const rows = await rpc<Workspace[]>('envax_list_workspaces');
      setWorkspaces(rows);
      setWorkspaceId((current) => rows.some((item) => item.id === current) ? current : rows[0]?.id ?? '');
    });
  }, [session]);

  useEffect(() => {
    if (!session || !workspaceId || !supabase) {
      setAccounts([]); setAccountBalances([]); setObligations([]); setPayments([]); setPaymentAdvances([]); setPostings([]); setOperations([]); setCounterparties([]); setCategories([]); setBudgets([]); setAuditEvents([]); setAuditHasMore(false); return;
    }
    if (!workspace) return;
    if (verifierOnly) {
      setAccounts([]); setAccountBalances([]); setObligations([]); setInstallmentSchedules([]); setPayments([]); setPaymentAdvances([]); setPostings([]); setOperations([]); setCounterparties([]); setCategories([]); setBudgets([]); return;
    }
    void refreshWorkspaceData();
  }, [session, workspaceId, workspace?.role]);

  useEffect(() => {
    if (view === 'access' && !canManageAccess) setView('overview');
  }, [view, canManageAccess]);

  useEffect(() => {
    if (view === 'budgets' && !canManageBudgets) setView('overview');
  }, [view, canManageBudgets]);

  useEffect(() => {
    if (view === 'advances' && !canManageBudgets) setView('overview');
  }, [view, canManageBudgets]);

  useEffect(() => {
    if (view === 'installments' && verifierOnly) setView('audit');
  }, [view, verifierOnly]);

  useEffect(() => {
    if (view === 'audit' && !canViewAudit) setView('overview');
  }, [view, canViewAudit]);

  useEffect(() => {
    if (verifierOnly && view !== 'audit') setView('audit');
  }, [view, verifierOnly]);

  useEffect(() => {
    if (view === 'audit' && canViewAudit && session && workspaceId) void loadAuditEvents(false);
  }, [view, canViewAudit, session, workspaceId]);

  useEffect(() => {
    if (!session || !workspaceId || !supabase || verifierOnly) {
      setInstallmentSchedules([]); setInstallmentScheduleErrorText(''); return;
    }
    void loadInstallmentSchedules();
  }, [session, workspaceId, verifierOnly]);

  const rpc = useCallback(async <T,>(name: string, args?: Record<string, unknown>): Promise<T> => {
    if (!supabase) throw new Error('CONFIG_REQUIRED');
    const { data, error: rpcError } = await supabase.rpc(name, args);
    if (rpcError) throw rpcError;
    return data as T;
  }, []);

  async function run(action: () => Promise<void>) {
    setError(''); setNotice(''); setLoading(true);
    try { await action(); }
    catch (reason) { setError(describeError(reason)); }
    finally { setLoading(false); }
  }

  async function refreshWorkspaceData() {
    if (!workspaceId) return;
    await run(async () => {
      const [nextAccounts, nextBalances, nextObligations, nextPayments, nextPostings, nextOperations, nextCounterparties, nextCategories, nextBudgets, nextAdvances] = await Promise.all([
        rpc<Account[]>('envax_list_accounts', { p_workspace: workspaceId }),
        rpc<AccountBalance[]>('envax_list_account_balances', { p_workspace: workspaceId }),
        rpc<Obligation[]>('envax_obligation_balances', { p_workspace: workspaceId }),
        rpc<Payment[]>('envax_list_payments', { p_workspace: workspaceId, p_limit: 100, p_before: null, p_before_id: null }),
        rpc<Posting[]>('envax_list_account_postings', { p_workspace: workspaceId, p_limit: 100 }),
        rpc<Operation[]>('envax_list_operations', { p_workspace: workspaceId, p_limit: 100, p_before: null, p_before_id: null }),
        rpc<Counterparty[]>('envax_list_counterparties', { p_workspace: workspaceId }),
        rpc<Category[]>('envax_list_categories', { p_workspace: workspaceId }),
        canManageBudgets ? rpc<Budget[]>('envax_list_budgets', { p_workspace: workspaceId }) : Promise.resolve([] as Budget[]),
        canManageBudgets ? rpc<PaymentAdvance[]>('envax_list_payment_advances', { p_workspace: workspaceId, p_limit: 50 }) : Promise.resolve([] as PaymentAdvance[]),
      ]);
      setAccounts(nextAccounts); setAccountBalances(nextBalances); setObligations(nextObligations); setPayments(nextPayments); setPostings(nextPostings); setOperations(nextOperations); setCounterparties(nextCounterparties); setCategories(nextCategories); setBudgets(nextBudgets); setPaymentAdvances(nextAdvances);
      await loadInstallmentSchedules();
    });
  }

  async function loadInstallmentSchedules() {
    try {
      const rows = await rpc<InstallmentScheduleRow[]>('envax_list_installment_schedules', { p_workspace: workspaceId, p_limit: 50 });
      setInstallmentSchedules(rows);
      setInstallmentScheduleErrorText('');
    } catch (reason) {
      setInstallmentScheduleErrorText(describeError(reason));
    }
  }

  async function createInstallmentSchedule(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const obligation = openObligations.find((item) => item.id === selectedScheduleObligation?.id);
    if (!obligation || verifierOnly) { setError('Elegí una obligación pendiente válida.'); return; }
    const today = todayInBogota();
    const validationError = installmentScheduleError(obligation.amount_minor, installmentDrafts, today);
    if (validationError) {
      const messages: Record<string, string> = {
        NO_INSTALLMENTS: 'Agregá al menos una cuota.',
        INVALID_AMOUNT: 'Cada importe debe ser un entero positivo y seguro.',
        INVALID_DATE: 'Cada vencimiento debe ser una fecha válida de hoy o posterior.',
        TOTAL_MISMATCH: 'La suma de las cuotas debe coincidir exactamente con el valor original de la obligación.',
      };
      setError(messages[validationError] ?? 'Revisá las cuotas ingresadas.'); return;
    }
    const installments = installmentDrafts.map((item) => ({ due_date: item.due_date, amount_minor: toSafeJsonInteger(parseInstallmentAmount(item.amount)!)! }));
    await run(async () => {
      await rpc<string>('envax_create_installment_schedule', {
        p_workspace: workspaceId, p_obligation: obligation.id, p_installments: installments, p_key: crypto.randomUUID(),
      });
      setInstallmentDrafts([{ due_date: '', amount: '' }]);
      await loadInstallmentSchedules();
      setNotice('Cronograma registrado. Los pagos y saldos se muestran según los datos recibidos del sistema.');
    });
  }

  async function registerPaymentAdvance(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const element = event.currentTarget;
    const form = new FormData(element);
    const payment = advanceEligiblePayments.find((item) => item.id === String(form.get('payment')));
    const counterpartyId = String(form.get('counterparty') ?? '');
    const counterparty = counterparties.find((item) => item.counterparty_id === counterpartyId && item.active);
    if (!canManageBudgets) { setError('Solo owner o admin puede formalizar anticipos.'); return; }
    if (!payment || !payment.unapplied_minor || BigInt(payment.unapplied_minor) <= 0n) {
      setError('Elegí un movimiento existente con saldo positivo sin aplicar.'); return;
    }
    if (!counterparty) { setError('Elegí un tercero activo para asociar el anticipo.'); return; }
    await run(async () => {
      await rpc<string>('envax_register_payment_advance', {
        p_workspace: workspaceId, p_payment: payment.id, p_counterparty: counterparty.counterparty_id, p_key: crypto.randomUUID(),
      });
      const [nextPayments, nextAdvances] = await Promise.all([
        rpc<Payment[]>('envax_list_payments', { p_workspace: workspaceId, p_limit: 100, p_before: null, p_before_id: null }),
        rpc<PaymentAdvance[]>('envax_list_payment_advances', { p_workspace: workspaceId, p_limit: 50 }),
      ]);
      setPayments(nextPayments); setPaymentAdvances(nextAdvances); setAdvancePaymentId('');
      element.reset();
      setNotice('Anticipo formalizado como clasificación del movimiento existente; no se creó otro pago ni una obligación.');
    });
  }

  async function loadAuditEvents(append: boolean) {
    if (!workspaceId || !canViewAudit) return;
    const cursor = append ? auditEvents[auditEvents.length - 1] : undefined;
    if (!append) { setAuditEvents([]); setAuditHasMore(false); }
    await run(async () => {
      const rows = await rpc<AuditEvent[]>('envax_list_audit_events', {
        p_workspace: workspaceId, p_limit: 100,
        p_before: cursor?.created_at ?? null, p_before_id: cursor?.event_id ?? null,
      });
      setAuditEvents((current) => append ? [...current, ...rows] : rows);
      setAuditHasMore(rows.length === 100);
    });
  }

  async function submitAuth(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const form = new FormData(event.currentTarget);
    const email = String(form.get('email') ?? '').trim(); const password = String(form.get('password') ?? '');
    await run(async () => {
      if (!supabase) return;
      const result = authMode === 'in'
        ? await supabase.auth.signInWithPassword({ email, password })
        : await supabase.auth.signUp({ email, password, options: { data: { full_name: String(form.get('fullName') ?? '').trim() } } });
      if (result.error) throw result.error;
      if (authMode === 'up' && !result.data.session) setNotice('Cuenta creada. Revisá tu correo para confirmar el acceso.');
      else setNotice(authMode === 'up' ? 'Cuenta creada.' : 'Sesión iniciada.');
      setSession(result.data.session);
    });
  }

  async function requestPasswordReset(email: string) {
    await run(async () => {
      if (!supabase) return;
      const { error: resetError } = await supabase.auth.resetPasswordForEmail(email, { redirectTo: window.location.origin });
      if (resetError) throw resetError;
      setNotice('Si el correo está registrado, vas a recibir instrucciones para recuperar el acceso.');
    });
  }

  async function updateRecoveredPassword(password: string) {
    await run(async () => {
      if (!supabase) return;
      const { error: updateError } = await supabase.auth.updateUser({ password });
      if (updateError) throw updateError;
      setRecoveryMode(null);
      setNotice('Contraseña actualizada.');
    });
  }

  async function createWorkspace(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    await run(async () => {
      const id = await rpc<string>('envax_create_workspace', { p_name: String(form.get('name') ?? '').trim(), p_kind: String(form.get('kind')) });
      const rows = await rpc<Workspace[]>('envax_list_workspaces'); setWorkspaces(rows); setWorkspaceId(id); setNotice('Espacio creado.'); setCreatingWorkspace(false);
      element.reset();
    });
  }

  async function acceptWorkspaceInvitation(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const parsed = parseInvitationCode(invitationCode);
    if (!parsed) { setError('El código no tiene el formato esperado. Pedí a quien te invitó el código completo.'); return; }
    await run(async () => {
      const acceptedWorkspaceId = await rpc<string>('envax_accept_invitation', {
        p_invitation: parsed.invitationId,
        p_token: parsed.token,
      });
      const rows = await rpc<Workspace[]>('envax_list_workspaces');
      setWorkspaces(rows);
      setWorkspaceId(acceptedWorkspaceId);
      setView('overview');
      setInvitationCode('');
      setNotice('Te uniste al espacio.');
    });
  }

  async function createAccount(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    await run(async () => {
      await rpc<string>('envax_create_account', { p_workspace: workspaceId, p_label: String(form.get('label') ?? '').trim(), p_kind: String(form.get('kind')), p_currency: 'COP' });
      setNotice('Cuenta creada.'); element.reset(); await refreshWorkspaceData();
    });
  }

  async function recordAccountOpeningBalance(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    const amount = parseNonNegativeWholeAmount(String(form.get('amount') ?? ''));
    const effectiveDate = String(form.get('effective_date') ?? '');
    if (amount === null) { setError('Ingresá un saldo inicial válido en unidades enteras.'); return; }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(effectiveDate) || form.get('confirm') !== 'yes') {
      setError('Elegí la fecha real del saldo y confirmá que coincide con el valor de la cuenta.'); return;
    }
    await run(async () => {
      await rpc<string>('envax_record_opening_balance', {
        p_workspace: workspaceId, p_account: String(form.get('account')), p_amount: amount.toString(),
        p_currency: String(form.get('currency')), p_effective_at: `${effectiveDate}T00:00:00-05:00`, p_key: crypto.randomUUID(),
      });
      element.reset(); await refreshWorkspaceData(); setNotice('Saldo inicial registrado de forma inmutable.');
    });
  }

  async function recordAccountAdjustment(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    const delta = parseSignedWholeAmount(String(form.get('delta') ?? ''));
    const effectiveDate = String(form.get('effective_date') ?? '');
    if (delta === null) { setError('Ingresá un ajuste distinto de cero en unidades enteras; usá signo negativo para disminuir.'); return; }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(effectiveDate)) { setError('Elegí una fecha válida para el ajuste.'); return; }
    await run(async () => {
      await rpc<string>('envax_record_account_adjustment', {
        p_workspace: workspaceId, p_account: String(form.get('account')), p_delta: delta.toString(),
        p_reason: String(form.get('reason') ?? '').trim(), p_occurred_at: `${effectiveDate}T00:00:00-05:00`, p_key: crypto.randomUUID(),
      });
      element.reset(); await refreshWorkspaceData(); setNotice('Ajuste registrado como movimiento compensatorio auditable.');
    });
  }

  async function createObligation(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element); const amount = parseWholeAmount(String(form.get('amount') ?? ''));
    if (!amount) { setError('Ingresá un valor entero en pesos mayor que cero.'); return; }
    const direction = String(form.get('direction'));
    const kind = String(form.get('kind'));
    await run(async () => {
      await rpc<string>('envax_create_obligation', {
        p_workspace: workspaceId, p_kind: kind, p_condition: String(form.get('condition')),
        p_direction: direction, p_amount: amount.toString(), p_currency: 'COP',
        p_due: String(form.get('due') ?? '') || null, p_reference: String(form.get('reference') ?? '').trim() || null,
        p_key: crypto.randomUUID(), p_category: String(form.get('category') ?? '') || null,
      });
      setNotice('Obligación registrada.'); element.reset(); await refreshWorkspaceData();
    });
  }

  async function recordOperation(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    const amount = parseWholeAmount(String(form.get('amount') ?? ''));
    if (!amount) { setError('Ingresá un valor entero en pesos mayor que cero.'); return; }
    await run(async () => {
      await rpc<string>('envax_record_operation', {
        p_workspace: workspaceId, p_kind: String(form.get('kind')), p_amount: amount.toString(), p_currency: 'COP',
        p_direction: String(form.get('direction')), p_condition: String(form.get('condition')),
        p_reference: String(form.get('reference') ?? '').trim() || null, p_counterparty: String(form.get('counterparty') ?? '') || null,
        p_status: String(form.get('status')), p_key: crypto.randomUUID(), p_category: String(form.get('category') ?? '') || null,
      });
      setNotice('Operación registrada sin crear una obligación.'); element.reset(); await refreshWorkspaceData();
    });
  }

  async function createCategory(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    await run(async () => {
      await rpc<string>('envax_create_category', {
        p_workspace: workspaceId, p_name: String(form.get('name') ?? '').trim(),
        p_direction: String(form.get('direction')), p_key: crypto.randomUUID(),
      });
      element.reset(); await refreshWorkspaceData(); setNotice('Categoría creada.');
    });
  }

  async function deactivateCategory(categoryId: string, name: string) {
    if (!window.confirm(`¿Desactivar la categoría ${name}? La clasificación histórica se conserva.`)) return;
    await run(async () => {
      await rpc<void>('envax_deactivate_category', { p_workspace: workspaceId, p_category: categoryId });
      await refreshWorkspaceData(); setNotice('Categoría desactivada; los registros históricos no se modificaron.');
    });
  }

  async function createBudget(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    const amount = parseWholeAmount(String(form.get('amount') ?? ''));
    if (!amount) { setError('Ingresá un límite positivo en pesos enteros.'); return; }
    const month = String(form.get('month') ?? '');
    await run(async () => {
      await rpc<string>('envax_create_budget', {
        p_workspace: workspaceId, p_category: String(form.get('category')), p_month: `${month}-01`,
        p_amount: amount.toString(), p_currency: 'COP', p_key: crypto.randomUUID(),
      });
      element.reset(); await refreshWorkspaceData(); setNotice('Presupuesto mensual creado. El gasto real se calcula desde movimientos registrados y reversos.');
    });
  }

  async function updateBudget(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const form = new FormData(event.currentTarget);
    const amount = parseWholeAmount(String(form.get('amount') ?? ''));
    if (!amount) { setError('Ingresá un límite positivo en pesos enteros.'); return; }
    await run(async () => {
      await rpc<void>('envax_update_budget', { p_workspace: workspaceId, p_budget: String(form.get('budget')), p_amount: amount.toString() });
      await refreshWorkspaceData(); setNotice('Límite del presupuesto actualizado.');
    });
  }

  async function createCounterparty(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    await run(async () => {
      await rpc<string>('envax_create_counterparty', {
        p_workspace: workspaceId, p_name: String(form.get('name') ?? '').trim(),
        p_kind: String(form.get('kind')), p_key: crypto.randomUUID(),
      });
      element.reset();
      await refreshWorkspaceData();
      setNotice('Tercero registrado.');
    });
  }

  async function deactivateCounterparty(counterpartyId: string, name: string) {
    if (!window.confirm(`¿Desactivar a ${name}? Se conserva el historial y ya no se podrá asociar a operaciones nuevas.`)) return;
    await run(async () => {
      await rpc<void>('envax_deactivate_counterparty', { p_workspace: workspaceId, p_counterparty: counterpartyId });
      await refreshWorkspaceData();
      setNotice('Tercero desactivado; el historial se conservó.');
    });
  }

  async function recordPayment(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element); const amount = parseWholeAmount(String(form.get('amount') ?? ''));
    const allocationAmount = String(form.get('allocationAmount') ?? '').trim() ? parseWholeAmount(String(form.get('allocationAmount'))) : null;
    if (!amount) { setError('Ingresá un valor entero en pesos mayor que cero.'); return; }
    if (String(form.get('allocationAmount') ?? '').trim() && !allocationAmount) { setError('El abono aplicado debe ser un valor entero mayor que cero.'); return; }
    if (allocationAmount && allocationAmount > amount) { setError('No podés aplicar más de lo que recibiste o entregaste.'); return; }
    const allocationJsonAmount = allocationAmount === null ? null : toSafeJsonInteger(allocationAmount);
    if (allocationAmount !== null && allocationJsonAmount === null) { setError('El abono aplicado supera el límite seguro del formato JSON actual. Registrá el pago sin aplicarlo y luego usá importes compatibles.'); return; }
    const account = accounts.find((item) => item.id === String(form.get('account')));
    if (!account || (account.kind === 'cash') !== (String(form.get('method')) === 'cash')) { setError('El medio de pago debe coincidir con el tipo de cuenta: efectivo para caja y transferencia u otro medio para cuentas financieras.'); return; }
    const obligationId = String(form.get('obligation') ?? '');
    const allocations = allocationJsonAmount !== null && obligationId ? [{ obligation_id: obligationId, amount_minor: allocationJsonAmount }] : [];
    await run(async () => {
      await rpc<string>('envax_record_payment', {
        p_workspace: workspaceId, p_account: String(form.get('account')), p_direction: String(form.get('direction')),
        p_method: String(form.get('method')), p_amount: amount.toString(), p_currency: 'COP', p_occurred: new Date().toISOString(),
        p_key: crypto.randomUUID(), p_allocations: allocations, p_category: String(form.get('category') ?? '') || null,
      });
      setNotice('Movimiento registrado.'); element.reset(); await refreshWorkspaceData();
    });
  }

  async function applyPayment(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element); const amount = parseWholeAmount(String(form.get('amount') ?? ''));
    if (!amount) { setError('Ingresá un valor entero en pesos mayor que cero.'); return; }
    const allocationJsonAmount = toSafeJsonInteger(amount);
    if (allocationJsonAmount === null) { setError('El importe supera el límite seguro del formato JSON actual para aplicar pagos.'); return; }
    await run(async () => {
      await rpc<string>('envax_apply_payment', {
        p_workspace: workspaceId, p_payment: String(form.get('payment')), p_key: crypto.randomUUID(),
        p_allocations: [{ obligation_id: String(form.get('obligation')), amount_minor: allocationJsonAmount }],
      });
      setNotice('Pago aplicado a la obligación.'); element.reset(); await refreshWorkspaceData();
    });
  }

  async function reverseUnappliedPayment(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    const payment = payments.find((item) => item.id === String(form.get('payment')));
    const amount = parseWholeAmount(String(form.get('amount') ?? ''));
    const reason = String(form.get('reason') ?? '').trim();
    if (!payment || amount === null || !canReverseUnappliedAmount(amount, payment.unapplied_minor)) {
      setError('El importe debe ser positivo y no superar el saldo todavía sin aplicar.'); return;
    }
    if (reason.length < 3 || reason.length > 240) { setError('Indicá un motivo de reversión de 3 a 240 caracteres.'); return; }
    await run(async () => {
      await rpc<string>('envax_reverse_payment', {
        p_workspace: workspaceId, p_payment: payment.id, p_amount: amount.toString(),
        p_allocations: [], p_key: crypto.randomUUID(), p_reason: reason,
      });
      setNotice('Reversión registrada. El movimiento original y su historial se conservan.');
      element.reset(); await refreshWorkspaceData();
    });
  }

  async function recordTransfer(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const element = event.currentTarget; const form = new FormData(element);
    const amount = parseWholeAmount(String(form.get('amount') ?? ''));
    if (!amount) { setError('Ingresá un valor entero en pesos mayor que cero.'); return; }
    const source = accounts.find((item) => item.id === String(form.get('source')));
    const destination = accounts.find((item) => item.id === String(form.get('destination')));
    if (!source || !destination || !canTransferBetween(source, destination)) {
      setError('Elegí dos cuentas distintas, activas, de la misma moneda y con permiso para registrar.'); return;
    }
    await run(async () => {
      await rpc<string>('envax_record_internal_transfer', {
        p_workspace: workspaceId, p_source_account: source.id, p_destination_account: destination.id,
        p_amount: amount.toString(), p_currency: source.currency, p_occurred: new Date().toISOString(), p_key: crypto.randomUUID(),
      });
      setNotice('Traslado interno registrado. No se contabilizó como ingreso ni egreso.');
      element.reset(); await refreshWorkspaceData();
    });
  }

  if (!configReady) return <ConfigNotice />;
  if (!authReady) return <main className="center"><p role="status">Cargando sesión…</p></main>;
  if (recoveryMode === 'request') return <PasswordRecovery mode="request" onRequest={requestPasswordReset} onUpdate={updateRecoveredPassword} onBack={() => { setRecoveryMode(null); setError(''); setNotice(''); }} loading={loading} error={error} notice={notice} />;
  if (recoveryMode === 'update') return <PasswordRecovery mode="update" onRequest={requestPasswordReset} onUpdate={updateRecoveredPassword} onBack={() => { setRecoveryMode(null); setAuthMode('in'); setError(''); setNotice(''); }} loading={loading} error={error} notice={notice} />;
  if (!session) return <AuthScreen mode={authMode} setMode={setAuthMode} onSubmit={submitAuth} onRecover={() => { setRecoveryMode('request'); setError(''); setNotice(''); }} loading={loading} error={error} notice={notice} />;

  const tabs: { id: View; label: string }[] = verifierOnly
    ? [{ id: 'audit', label: 'Auditoría' }]
    : [
      { id: 'verify', label: 'Validar pagos' }, { id: 'overview', label: 'Resumen' }, { id: 'operations', label: 'Operaciones' }, { id: 'obligations', label: 'Obligaciones' }, { id: 'installments', label: 'Cuotas' },
      { id: 'payments', label: 'Movimientos' }, { id: 'transfers', label: 'Traslados' }, { id: 'accounts', label: 'Cuentas' }, { id: 'counterparties', label: 'Terceros' }, { id: 'categories', label: 'Categorías' },
    ];
  if (canManageBudgets) tabs.splice(tabs.findIndex((tab) => tab.id === 'payments') + 1, 0, { id: 'advances', label: 'Anticipos' });
  if (canManageBudgets) tabs.push({ id: 'budgets', label: 'Presupuestos' });
  if (canViewAudit && !verifierOnly) tabs.push({ id: 'audit', label: 'Auditoría' });
  if (canManageAccess) tabs.push({ id: 'access', label: 'Acceso' });
  return <div className="app-shell">
    <header className="topbar"><a className="brand" href="#inicio" aria-label="ENVAX Pay, inicio"><span className="brand-mark">E</span><span>ENVAX <b>Pay</b></span></a>
      <div className="top-actions"><span className="user-email">{session.user.email}</span><button className="button quiet" onClick={() => void supabase?.auth.signOut()}>Cerrar sesión</button></div>
    </header>
    <main className="main-content">
      <div className="page-heading"><div><p className="eyebrow">{verifierOnly ? 'MODO SOLO LECTURA' : 'GESTIÓN FINANCIERA'}</p><h1>Hola, {displayName(session.user.user_metadata, session.user.email)}</h1><p className="muted">{verifierOnly ? 'Consultá el historial de auditoría sin modificar registros.' : 'Tus movimientos y obligaciones, en un solo lugar.'}</p></div>
        {workspaces.length > 0 && <div className="workspace-controls"><label className="workspace-picker">Espacio<select value={workspaceId} onChange={(event) => setWorkspaceId(event.target.value)} aria-label="Seleccionar espacio">{workspaces.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}</select></label>{!verifierOnly && <button className="button secondary" onClick={() => setCreatingWorkspace(true)}>Nuevo espacio</button>}</div>}
      </div>
      {error && <div role="alert" className="alert error">{error}</div>}{notice && <div role="status" className="alert success">{notice}</div>}
      {loading && <div className="loading-line" role="status">Actualizando…</div>}
      {!verifierOnly && <details className="panel invite-acceptance"><summary>¿Te invitaron a un espacio? Aceptar invitación</summary><p className="muted">Ingresá el código completo que te compartió el administrador. Debés tener una cuenta con el mismo correo invitado y haberlo confirmado.</p><form className="inline-form" onSubmit={acceptWorkspaceInvitation}><label>Código de invitación<input value={invitationCode} onChange={(event) => setInvitationCode(event.target.value)} autoComplete="off" spellCheck={false} maxLength={140} required /></label><button className="button secondary" disabled={loading}>Aceptar invitación</button></form></details>}
      {!workspaces.length ? <WorkspaceSetup onSubmit={createWorkspace} loading={loading} /> : <>
        {creatingWorkspace && !verifierOnly && <WorkspaceSetup onSubmit={createWorkspace} loading={loading} onCancel={() => setCreatingWorkspace(false)} />}
        <nav className="tabs" aria-label="Secciones">{tabs.map((tab) => <button key={tab.id} className={view === tab.id ? 'tab active' : 'tab'} onClick={() => setView(tab.id)} aria-current={view === tab.id ? 'page' : undefined}>{tab.label}</button>)}</nav>
        {view === 'overview' && !verifierOnly && <section className="overview">
          <div className="welcome-card"><div><span className="eyebrow light">ESPACIO ACTIVO · {workspace?.kind === 'business' ? 'NEGOCIO' : workspace?.kind === 'family' ? 'FAMILIAR' : 'PERSONAL'}</span><h2>{workspace?.name}</h2><p>Registrá obligaciones y movimientos reales. Los saldos se calculan desde tus datos guardados.</p></div><button className="button white" onClick={() => setView('payments')}>Registrar movimiento <span aria-hidden="true">→</span></button></div>
          <div className="stat-grid"><Stat label="Por cobrar" value={formatMoneyTotals(openObligations.filter((item) => item.direction === 'receivable').map((item) => ({ currency: item.currency, amount_minor: item.balance_minor })))} hint="Saldo pendiente por moneda" />
            <Stat label="Por pagar" value={formatMoneyTotals(openObligations.filter((item) => item.direction === 'payable').map((item) => ({ currency: item.currency, amount_minor: item.balance_minor })))} hint="Saldo pendiente por moneda" />
            <Stat label="Cuentas activas" value={String(accounts.filter((item) => item.active).length)} hint="Cajas y medios" /></div>
          <div className="two-column"><section className="panel"><PanelTitle title="Obligaciones recientes" action="Ver todas" onAction={() => setView('obligations')} />{obligations.length ? <ObligationList items={obligations.slice(0, 5)} categories={categories} /> : <Empty text="Todavía no registraste obligaciones." />}</section>
            <section className="panel"><PanelTitle title="Últimos movimientos" action="Ver todos" onAction={() => setView('payments')} />{payments.length ? <PaymentList items={payments.slice(0, 5)} accounts={accounts} categories={categories} /> : <Empty text="Todavía no hay movimientos." />}</section></div>
          <section className="panel"><PanelTitle title="Saldos registrados" subtitle="Desde aperturas y movimientos guardados; no son confirmación bancaria." />
            {accountBalances.some((item) => item.initialized) ? <div className="list">{accountBalances.filter((item) => item.initialized && item.balance_minor !== null).map((item) => <div className="list-row" key={item.account_id}><div className="row-main"><strong>{item.label}</strong><small>{item.kind.replace('_', ' ')} · {item.currency} · Actualizado al {new Date(item.as_of).toLocaleDateString('es-CO')}</small></div><div className="row-end"><strong>{formatCurrency(item.balance_minor!, item.currency)}</strong></div></div>)}</div> : <Empty text="Todavía no registraste saldos iniciales. No mostramos valores estimados." />}
            {accountBalances.some((item) => !item.initialized) && <div className="inline-callout">Hay cuentas sin saldo inicial. <button className="text-button" onClick={() => setView('accounts')}>Revisar cuentas</button></div>}
          </section>
        </section>}
        {view === 'operations' && <div className="two-column align-start"><section className="panel"><PanelTitle title="Registrar operación" subtitle="La operación queda separada de cualquier obligación o movimiento de dinero." />
          <form className="stack-form" onSubmit={recordOperation}><label>Tipo<select name="kind"><option value="order">Pedido</option><option value="sale">Venta</option><option value="purchase">Compra</option><option value="expense">Gasto</option><option value="service">Servicio</option><option value="refund">Devolución</option><option value="loan">Préstamo</option><option value="other">Otra</option></select></label><label>Importe de referencia (COP)<input name="amount" required inputMode="numeric" placeholder="250000" /></label><label>Dirección prevista<select name="direction" value={operationDirection} onChange={(event) => setOperationDirection(event.target.value as 'in' | 'out')}><option value="in">Entrará dinero</option><option value="out">Saldrá dinero</option></select></label><label>Condición prevista<select name="condition"><option value="credit">Crédito / pendiente</option><option value="cash">Contado</option><option value="prepaid">Anticipado</option></select></label><label>Categoría (opcional)<select name="category"><option value="">Sin clasificar</option>{categories.filter((item) => item.active && (item.direction === 'both' || item.direction === (operationDirection === 'in' ? 'income' : 'expense'))).map((item) => <option key={item.category_id} value={item.category_id}>{item.name}</option>)}</select></label><label>Tercero (opcional)<select name="counterparty"><option value="">Sin tercero</option>{counterparties.filter((item) => item.active).map((item) => <option key={item.counterparty_id} value={item.counterparty_id}>{item.name} · {counterpartyKindLabel(item.kind)}</option>)}</select></label><label>Referencia opcional<input name="reference" maxLength={120} /></label><label>Estado inicial<select name="status"><option value="open">Abierta</option><option value="completed">Completada</option></select></label><button className="button primary" disabled={loading}>Guardar operación</button><small className="form-note">Esto no crea una deuda ni mueve dinero. Si necesitás registrar un saldo por cobrar o pagar, usá Obligaciones para crearla junto con su operación.</small></form>
        </section><section className="panel"><PanelTitle title="Operaciones recientes" subtitle="Ventas, compras, gastos, servicios y pedidos registrados." />{operations.length ? <OperationList items={operations} counterparties={counterparties} categories={categories} /> : <Empty text="Todavía no hay operaciones." />}</section></div>}
        {view === 'accounts' && <section className="panel page-panel"><PanelTitle title="Cuentas" subtitle="Saldos netos desde el saldo inicial real y los movimientos registrados. No equivalen a una confirmación del banco." />
          {(workspace?.role === 'owner' || workspace?.role === 'admin') && <form className="inline-form" onSubmit={createAccount}><label>Nombre<input name="label" required maxLength={120} placeholder="Ej. Caja principal" /></label><label>Tipo<select name="kind"><option value="cash">Efectivo</option><option value="bank">Banco</option><option value="wallet">Billetera</option><option value="card_clearing">Compensación tarjeta</option><option value="other">Otra</option></select></label><button className="button primary" disabled={loading}>Crear cuenta</button></form>}
          {accounts.length ? <div className="list">{accounts.map((account) => {
            const balance = accountBalances.find((item) => item.account_id === account.id);
            return <article className="list-row account-row" key={account.id}><span className="row-icon">$</span><div className="row-main"><strong>{account.label}</strong><small>{account.kind.replace('_', ' ')} · {account.currency}{account.can_record ? ' · Puede registrar' : ''}</small><small>{balance?.initialized && balance.balance_minor !== null && balance.opening_minor !== null ? `Saldo registrado ${formatCurrency(balance.balance_minor, balance.currency)} · apertura ${formatCurrency(balance.opening_minor, balance.currency)}` : 'Saldo inicial pendiente; no se estima el saldo.'}</small>
              {canManageBudgets && !balance?.initialized && <form className="stack-form account-opening-form" onSubmit={recordAccountOpeningBalance}><input type="hidden" name="account" value={account.id} /><input type="hidden" name="currency" value={account.currency} /><label>Saldo real inicial ({account.currency})<input name="amount" inputMode="numeric" required placeholder="0" /></label><label>Vigente desde<input name="effective_date" type="date" max={todayInBogota()} required /></label><label className="checkbox-label"><input name="confirm" type="checkbox" value="yes" required /> Confirmo que este es el saldo real de la cuenta en esa fecha.</label><button className="button secondary" disabled={loading}>Registrar saldo inicial</button><small className="form-note">No consulta el banco. El asiento inicial es inmutable; correcciones posteriores se registran aparte.</small></form>}
              {canManageBudgets && balance?.initialized && <details className="account-adjustment"><summary>Registrar ajuste compensatorio</summary><form className="stack-form" onSubmit={recordAccountAdjustment}><input type="hidden" name="account" value={account.id} /><label>Ajuste ({account.currency}; negativo para reducir)<input name="delta" inputMode="numeric" required placeholder="5000 o -5000" /></label><label>Motivo<input name="reason" required minLength={3} maxLength={240} placeholder="Ej. diferencia de arqueo" /></label><label>Fecha<input name="effective_date" type="date" max={todayInBogota()} required /></label><button className="button secondary" disabled={loading}>Guardar ajuste</button><small className="form-note">Se conserva el asiento original y se agrega un movimiento compensatorio auditado; no es una conciliación bancaria.</small></form></details>}
            </div><span className="status-pill">{account.active ? 'Activa' : 'Inactiva'}</span></article>;
          })}</div> : <Empty text="No hay cuentas todavía. Creá una caja o cuenta para empezar." />}
        </section>}
        {view === 'counterparties' && <section className="panel page-panel"><PanelTitle title="Terceros" subtitle="Clientes, proveedores y personas relacionadas con operaciones. Desactivar conserva los vínculos históricos." />
          <form className="inline-form" onSubmit={createCounterparty}><label>Nombre<input name="name" required maxLength={180} /></label><label>Tipo<select name="kind"><option value="customer">Cliente</option><option value="supplier">Proveedor</option><option value="employee">Empleado</option><option value="courier">Domiciliario</option><option value="personal">Personal</option><option value="other">Otro</option></select></label><button className="button primary" disabled={loading}>Registrar tercero</button></form>
          {counterparties.length ? <div className="list">{counterparties.map((item) => <div className="list-row" key={item.counterparty_id}><div className="row-main"><strong>{item.name}</strong><small>{counterpartyKindLabel(item.kind)} · {item.created_at ? new Date(item.created_at).toLocaleDateString('es-CO') : 'Fecha no registrada'}</small></div><div className="row-end"><span className={`status-pill${item.active ? ' paid' : ''}`}>{item.active ? 'Activo' : 'Inactivo'}</span>{item.active && (workspace?.role === 'owner' || workspace?.role === 'admin') && <button className="button quiet" disabled={loading} onClick={() => void deactivateCounterparty(item.counterparty_id, item.name)}>Desactivar</button>}</div></div>)}</div> : <Empty text="Todavía no registraste terceros." />}
        </section>}
        {view === 'categories' && <section className="panel page-panel"><PanelTitle title="Categorías" subtitle="Clasificá ingresos y egresos sin cambiar ni duplicar los movimientos. Desactivar no elimina el historial." />
          {(workspace?.role === 'owner' || workspace?.role === 'admin') && <form className="inline-form" onSubmit={createCategory}><label>Nombre<input name="name" required maxLength={100} /></label><label>Aplica a<select name="direction"><option value="income">Ingresos</option><option value="expense">Egresos</option><option value="both">Ambos</option></select></label><button className="button primary" disabled={loading}>Crear categoría</button></form>}
          {categories.length ? <div className="list">{categories.map((item) => <div className="list-row" key={item.category_id}><div className="row-main"><strong>{item.name}</strong><small>{categoryDirectionLabel(item.direction)} · {item.created_at ? new Date(item.created_at).toLocaleDateString('es-CO') : 'Fecha no registrada'}</small></div><div className="row-end"><span className={`status-pill${item.active ? ' paid' : ''}`}>{item.active ? 'Activa' : 'Inactiva'}</span>{item.active && (workspace?.role === 'owner' || workspace?.role === 'admin') && <button className="button quiet" disabled={loading} onClick={() => void deactivateCategory(item.category_id, item.name)}>Desactivar</button>}</div></div>)}</div> : <Empty text="Todavía no hay categorías." />}
        </section>}
        {view === 'budgets' && canManageBudgets && <section className="panel page-panel"><PanelTitle title="Presupuestos mensuales" subtitle="El gasto real suma egresos categorizados del mes, netos de sus reversos. No incluye estimaciones ni operaciones sin movimiento registrado." />
          {categories.some((item) => item.active && (item.direction === 'expense' || item.direction === 'both')) ? <form className="inline-form" onSubmit={createBudget}><label>Categoría de egreso<select name="category" required>{categories.filter((item) => item.active && (item.direction === 'expense' || item.direction === 'both')).map((item) => <option key={item.category_id} value={item.category_id}>{item.name}</option>)}</select></label><label>Mes<input name="month" type="month" required /></label><label>Límite (COP)<input name="amount" inputMode="numeric" required placeholder="1000000" /></label><button className="button primary" disabled={loading}>Crear presupuesto</button></form> : <div className="inline-callout">Primero creá una categoría de egreso para poder presupuestarla. <button className="text-button" onClick={() => setView('categories')}>Ir a categorías</button></div>}
          {budgets.length ? <div className="list">{budgets.map((budget) => <article className="list-row budget-row" key={budget.budget_id}><div className="row-main"><strong>{budget.category_name} · {new Date(`${budget.month_start}T12:00:00-05:00`).toLocaleDateString('es-CO', { month: 'long', year: 'numeric' })}</strong><small>Gastado {formatCurrency(budget.actual_minor, budget.currency)} de {formatCurrency(budget.limit_minor, budget.currency)} · Restante {formatCurrency(budget.remaining_minor, budget.currency)}</small><progress max={100} value={budgetUsagePercent(budget)} aria-label={`${budget.category_name}: ${budgetUsagePercent(budget)} por ciento del presupuesto utilizado`} /></div><form className="inline-form budget-update" onSubmit={updateBudget}><input type="hidden" name="budget" value={budget.budget_id} /><label>Nuevo límite<input name="amount" inputMode="numeric" required aria-label={`Nuevo límite para ${budget.category_name}`} placeholder={String(budget.limit_minor)} /></label><button className="button secondary" disabled={loading}>Actualizar</button></form></article>)}</div> : <Empty text="Todavía no hay presupuestos. Elegí una categoría de egresos para empezar." />}
        </section>}
        {view === 'audit' && canViewAudit && <AuditPanel events={auditEvents} canLoadMore={auditHasMore} loading={loading} onLoadMore={() => void loadAuditEvents(true)} />}
        {view === 'verify' && workspace && !verifierOnly && <VerifyPanel key={workspaceId + session.user.id} workspaceId={workspaceId} role={workspace.role} accounts={accounts} rpc={rpc} />}
        {view === 'access' && canManageAccess && workspace && <WorkspaceAccessPanel workspaceId={workspaceId} actorRole={workspace.role} rpc={rpc} />}
        {view === 'transfers' && <section className="panel page-panel"><PanelTitle title="Traslado entre cuentas" subtitle="Movimiento interno; no crea ingresos, egresos ni pagos a obligaciones." />
          {recordableAccounts.length < 2 ? <div className="inline-callout">Necesitás al menos dos cuentas activas con permiso para registrar. <button className="text-button" onClick={() => setView('accounts')}>Administrar cuentas</button></div> : <form className="stack-form transfer-form" onSubmit={recordTransfer}>
            <label>Cuenta de origen<select name="source" required>{recordableAccounts.map((account) => <option key={account.id} value={account.id}>{account.label} · {account.currency}</option>)}</select></label>
            <label>Cuenta de destino<select name="destination" required>{recordableAccounts.map((account) => <option key={account.id} value={account.id}>{account.label} · {account.currency}</option>)}</select></label>
            <label>Importe<input name="amount" inputMode="numeric" required placeholder="50000" /></label>
            <button className="button primary" disabled={loading}>Registrar traslado</button>
          </form>}
        </section>}
        {view === 'obligations' && <section className="panel page-panel"><PanelTitle title="Obligaciones" subtitle="Compras, ventas, gastos y servicios con saldo por cobrar o pagar." action="Programar cuotas" onAction={() => setView('installments')} />
          <form className="form-grid" onSubmit={createObligation}><label>Operación<select name="kind" onChange={(event) => { if (event.target.value === 'sale') setObligationDirection('receivable'); if (['purchase', 'expense'].includes(event.target.value)) setObligationDirection('payable'); }}><option value="sale">Venta</option><option value="purchase">Compra</option><option value="expense">Gasto</option><option value="service">Servicio</option><option value="loan">Préstamo</option><option value="other">Otra</option></select></label>
            <label>Dirección<select name="direction" value={obligationDirection} onChange={(event) => setObligationDirection(event.target.value)}><option value="receivable">Por cobrar</option><option value="payable">Por pagar</option></select></label><label>Condición<select name="condition"><option value="credit">Crédito</option><option value="cash">Contado</option><option value="prepaid">Anticipado</option></select></label>
            <label>Categoría (opcional)<select name="category"><option value="">Sin clasificar</option>{categories.filter((item) => item.active && (item.direction === 'both' || item.direction === (obligationDirection === 'receivable' ? 'income' : 'expense'))).map((item) => <option key={item.category_id} value={item.category_id}>{item.name}</option>)}</select></label><label>Valor total (COP)<input name="amount" inputMode="numeric" required placeholder="250000" /></label><label>Vencimiento<input name="due" type="date" /></label><label>Referencia opcional<input name="reference" maxLength={120} placeholder="Factura o nota" /></label><button className="button primary" disabled={loading}>Registrar obligación</button></form>
          {obligations.length ? <ObligationList items={obligations} categories={categories} /> : <Empty text="No hay obligaciones. Al registrar una, va a aparecer acá." />}
        </section>}
        {view === 'installments' && <div className="two-column align-start installment-page">
          <section className="panel"><PanelTitle title="Programar cuotas" subtitle="Distribuí el valor original de una obligación en vencimientos. El backend valida permisos y reglas definitivas." />
            {!openObligations.length ? <Empty text="No hay obligaciones con saldo pendiente para programar." /> : !canManageBudgets ? <div className="inline-callout">Solo owner o admin puede crear cronogramas. Los cronogramas existentes se pueden consultar a la derecha.</div> : <form className="stack-form" onSubmit={createInstallmentSchedule}>
              <label>Obligación<select name="obligation" required value={selectedScheduleObligation?.id ?? ''} onChange={(event) => setSelectedScheduleObligationId(event.target.value)}>{openObligations.map((item) => <option key={item.id} value={item.id}>{item.direction === 'receivable' ? 'Por cobrar' : 'Por pagar'} · {formatCurrency(item.amount_minor, item.currency)} · saldo {formatCurrency(item.balance_minor, item.currency)}</option>)}</select></label>
              {selectedScheduleObligation && <div className="inline-callout schedule-obligation-summary"><span>Valor original <strong>{formatCurrency(selectedScheduleObligation.amount_minor, selectedScheduleObligation.currency)}</strong></span><span>Saldo pendiente <strong>{formatCurrency(selectedScheduleObligation.balance_minor, selectedScheduleObligation.currency)}</strong></span><small>El total de las cuotas debe ser igual al valor original. El saldo pendiente se muestra por separado.</small></div>}
              <div className="installment-editor-heading"><h3>Vencimientos</h3><button type="button" className="button quiet" onClick={() => setInstallmentDrafts((rows) => [...rows, { due_date: '', amount: '' }])}>＋ Agregar cuota</button></div>
              {installmentDrafts.map((installment, index) => <div className="installment-input-row" key={index}>
                <label>Cuota {index + 1} · fecha<input type="date" name="due_date" value={installment.due_date} min={todayInBogota()} required onChange={(event) => setInstallmentDrafts((rows) => rows.map((row, rowIndex) => rowIndex === index ? { ...row, due_date: event.target.value } : row))} /></label>
                <label>Importe ({selectedScheduleObligation?.currency ?? 'moneda'})<input name="amount" inputMode="numeric" value={installment.amount} placeholder="250000" required onChange={(event) => setInstallmentDrafts((rows) => rows.map((row, rowIndex) => rowIndex === index ? { ...row, amount: event.target.value } : row))} /></label>
                {installmentDrafts.length > 1 && <button type="button" className="text-button remove-installment" aria-label={`Quitar cuota ${index + 1}`} onClick={() => setInstallmentDrafts((rows) => rows.filter((_, rowIndex) => rowIndex !== index))}>Quitar</button>}
              </div>)}
              <div className={`installment-total${installmentTotal === (selectedScheduleObligation ? BigInt(selectedScheduleObligation.amount_minor) : null) ? ' matched' : ''}`} aria-live="polite"><span>Total de cuotas</span><strong>{installmentTotal === null ? 'Importe inválido' : formatCurrency(installmentTotal, selectedScheduleObligation?.currency ?? 'COP')}</strong><small>{installmentTotal === (selectedScheduleObligation ? BigInt(selectedScheduleObligation.amount_minor) : null) ? 'Coincide con el valor original' : 'Debe coincidir exactamente con el valor original'}</small></div>
              <button className="button primary" disabled={loading || !selectedScheduleObligation || installmentScheduleError(selectedScheduleObligation.amount_minor, installmentDrafts, todayInBogota()) !== null}>Guardar cronograma</button>
              <small className="form-note">La fecha y el total se verifican aquí para ayudarte; el backend es la autoridad. Un cronograma no confirma ni ejecuta pagos.</small>
            </form>}
          </section>
          <section className="panel"><PanelTitle title="Cronogramas registrados" subtitle="Cuotas, pagos aplicados y saldo por cuota según los datos del backend." />
            {installmentScheduleErrorText && <div className="alert error" role="alert">No se pudieron cargar los cronogramas: {installmentScheduleErrorText}</div>}
            {!installmentScheduleErrorText && installmentSchedules.length === 0 && <Empty text="Todavía no hay cronogramas registrados." />}
            {installmentSchedules.length > 0 && <InstallmentScheduleList rows={installmentSchedules} />}
            <small className="form-note">Los importes reflejan registros internos y no constituyen verificación bancaria.</small>
          </section>
        </div>}
        {view === 'advances' && canManageBudgets && <div className="two-column align-start advance-page">
          <section className="panel"><PanelTitle title="Formalizar anticipo" subtitle="Clasificá un movimiento de dinero que ya existe. No crea un segundo pago, ingreso, egreso ni obligación." />
            {!advanceEligiblePayments.length ? <Empty text="No hay movimientos con saldo positivo sin aplicar disponibles para seleccionar." /> : !counterparties.some((item) => item.active) ? <div className="inline-callout">Necesitás un tercero activo para asociar el anticipo. <button className="text-button" onClick={() => setView('counterparties')}>Administrar terceros</button></div> : <form className="stack-form" onSubmit={registerPaymentAdvance}>
              <label>Movimiento existente<select name="payment" required value={selectedAdvancePayment?.id ?? ''} onChange={(event) => setAdvancePaymentId(event.target.value)}>{advanceEligiblePayments.map((payment) => <option key={payment.id} value={payment.id}>{payment.direction === 'in' ? 'Dinero recibido' : 'Dinero entregado'} · {formatCurrency(payment.unapplied_minor!, payment.currency)} sin aplicar · {new Date(payment.occurred_at).toLocaleDateString('es-CO')}</option>)}</select></label>
              {selectedAdvancePayment && <div className="inline-callout advance-summary"><span>Saldo disponible <strong>{formatCurrency(selectedAdvancePayment.unapplied_minor!, selectedAdvancePayment.currency)}</strong></span><span>Dirección derivada del movimiento <strong>{advanceTargetDirection(selectedAdvancePayment.direction) === 'receivable' ? 'Por cobrar' : 'Por pagar'}</strong></span><small>La dirección no se puede editar: se deriva del sentido del pago existente.</small></div>}
              <label>Tercero activo<select name="counterparty" required defaultValue=""><option value="">Elegí un tercero</option>{counterparties.filter((item) => item.active).map((item) => <option key={item.counterparty_id} value={item.counterparty_id}>{item.name} · {counterpartyKindLabel(item.kind)}</option>)}</select></label>
              <button className="button primary" disabled={loading || !selectedAdvancePayment || !counterparties.some((item) => item.active)}>Formalizar anticipo</button>
              <small className="form-note">El saldo positivo es una preselección basada en los movimientos visibles; el backend vuelve a validar. Si el pago tiene cualquier asignación activa, la operación será rechazada. Formalizar no confirma recepción bancaria ni registra dinero nuevo.</small>
            </form>}
          </section>
          <section className="panel"><PanelTitle title="Anticipos formalizados" subtitle="Clasificaciones asociadas a movimientos existentes; el saldo restante es exacto y proviene del backend." />
            {paymentAdvances.length ? <div className="list">{paymentAdvances.map((advance) => <article className="list-row advance-row" key={advance.advance_id}><span className="row-icon blue">A</span><div className="row-main"><strong>{advance.counterparty_name} · {advance.target_direction === 'receivable' ? 'Por cobrar' : advance.target_direction === 'payable' ? 'Por pagar' : 'Dirección no reconocida'}</strong><small>Movimiento {advance.payment_id.slice(0, 8)} · Importe clasificado {formatCurrency(advance.amount_minor, advance.currency)} · {new Date(advance.created_at).toLocaleDateString('es-CO')}</small></div><div className="row-end"><strong>{formatCurrency(advance.remaining_minor, advance.currency)}</strong><span className="status-pill">Saldo restante · {advance.status}</span></div></article>)}</div> : <Empty text="Todavía no hay anticipos formalizados." />}
            <small className="form-note">Estos registros no son confirmaciones bancarias y no generan movimientos de dinero.</small>
          </section>
        </div>}
        {view === 'payments' && <div className="two-column align-start"><section className="panel"><PanelTitle title="Registrar movimiento" subtitle="Cada pago queda como un movimiento independiente." />
            {!recordableAccounts.length ? <div className="inline-callout">Primero necesitás una cuenta activa con permiso para registrar. <button className="text-button" onClick={() => setView('accounts')}>Crear una cuenta</button></div> : <form className="stack-form" onSubmit={recordPayment}>
              <label>Movimiento<select name="direction" value={paymentDirection} onChange={(event) => setPaymentDirection(event.target.value as 'in' | 'out')}><option value="in">Recibí dinero</option><option value="out">Entregué dinero</option></select></label><label>Cuenta<select name="account" required value={paymentAccount?.id ?? ''} onChange={(event) => setSelectedPaymentAccountId(event.target.value)}>{recordableAccounts.map((a) => <option key={a.id} value={a.id}>{a.label}</option>)}</select></label>
              <label>Medio<select key={paymentAccount?.kind} name="method"><option value="cash" disabled={paymentAccount?.kind !== 'cash'}>Efectivo</option><option value="transfer" disabled={paymentAccount?.kind === 'cash'}>Transferencia</option><option value="card" disabled={paymentAccount?.kind === 'cash'}>Tarjeta</option><option value="cheque" disabled={paymentAccount?.kind === 'cash'}>Cheque</option><option value="other" disabled={paymentAccount?.kind === 'cash'}>Otro</option></select></label><label>Valor (COP)<input name="amount" required inputMode="numeric" placeholder="200000" /></label>
              <label>Categoría (opcional)<select name="category"><option value="">Sin clasificar</option>{categories.filter((item) => item.active && (item.direction === 'both' || item.direction === (paymentDirection === 'in' ? 'income' : 'expense'))).map((item) => <option key={item.category_id} value={item.category_id}>{item.name}</option>)}</select></label><label>Aplicar a obligación<select name="obligation"><option value="">Dejar sin aplicar</option>{openObligations.map((o) => <option key={o.id} value={o.id}>{o.direction === 'receivable' ? 'Por cobrar' : 'Por pagar'} · saldo {formatCurrency(o.balance_minor, o.currency)}</option>)}</select></label><label>Valor a aplicar (COP)<input name="allocationAmount" inputMode="numeric" placeholder="Opcional" /></label><button className="button primary full" disabled={loading}>Guardar movimiento</button>
              <small className="form-note">El saldo sin aplicar queda disponible para asociarlo más tarde. No se valida con el banco automáticamente.</small>
            </form>}
          </section><section className="panel"><PanelTitle title="Movimientos recientes" subtitle="Pagos y anticipos registrados." />{payments.length ? <PaymentList items={payments} accounts={accounts} categories={categories} /> : <Empty text="No hay movimientos registrados." />}
            {payments.some((p) => p.unapplied_minor !== null && BigInt(p.unapplied_minor) > 0n) && openObligations.length > 0 && <div className="apply-box"><h3>Aplicar pago pendiente</h3><form className="stack-form" onSubmit={applyPayment}><label>Movimiento<select name="payment">{payments.filter((p) => p.unapplied_minor !== null && BigInt(p.unapplied_minor) > 0n).map((p) => <option key={p.id} value={p.id}>{p.direction === 'in' ? 'Ingreso' : 'Egreso'} · {p.unapplied_minor === null ? 'No disponible' : formatCurrency(p.unapplied_minor, p.currency)} disponible</option>)}</select></label><label>Obligación<select name="obligation">{openObligations.map((o) => <option key={o.id} value={o.id}>{o.direction === 'receivable' ? 'Por cobrar' : 'Por pagar'} · {formatCurrency(o.balance_minor, o.currency)} pendiente</option>)}</select></label><label>Importe a aplicar (COP)<input name="amount" required inputMode="numeric" /></label><button className="button secondary" disabled={loading}>Aplicar pago</button></form></div>}
            {payments.some((payment) => payment.unapplied_minor !== null && BigInt(payment.unapplied_minor) > 0n) && <div className="apply-box"><h3>Revertir saldo sin aplicar</h3><p className="form-note">Solo se puede revertir dinero que todavía no está asociado a una obligación. La acción queda auditada.</p><form className="stack-form" onSubmit={reverseUnappliedPayment}><label>Movimiento<select name="payment" required>{payments.filter((payment) => payment.unapplied_minor !== null && BigInt(payment.unapplied_minor) > 0n).map((payment) => <option key={payment.id} value={payment.id}>{payment.direction === 'in' ? 'Ingreso' : 'Egreso'} · {payment.unapplied_minor === null ? 'No disponible' : formatCurrency(payment.unapplied_minor, payment.currency)} disponible</option>)}</select></label><label>Importe a revertir (COP)<input name="amount" required inputMode="numeric" /></label><label>Motivo<input name="reason" required minLength={3} maxLength={240} placeholder="Ej. registro duplicado" /></label><button className="button secondary" disabled={loading}>Revertir saldo</button></form></div>}
          </section></div>}
        {view === 'overview' && <section className="panel ledger-panel"><PanelTitle title="Actividad de cuentas" subtitle="Apuntes de movimientos; los traslados internos no son ingresos ni egresos." />{postings.length ? <PostingList items={postings.slice(0, 12)} accounts={accounts} /> : <Empty text="La actividad de cuentas aparecerá cuando registres movimientos." />}</section>}
      </>}
    </main>
  </div>;
}

export function ConfigNotice() { return <main className="center"><section className="config-card"><div className="brand large"><span className="brand-mark">E</span><span>ENVAX <b>Pay</b></span></div><span className="config-icon" aria-hidden="true">⚙</span><h1>Falta conectar el backend</h1><p>Para iniciar, configurá la URL del proyecto Supabase y su clave pública <code>anon</code> en <code>web/.env</code>.</p><p className="small-muted">No uses una clave <code>service_role</code> en el navegador. Esta aplicación no se conecta hasta que ambas variables estén configuradas.</p><div className="config-vars"><code>VITE_SUPABASE_URL</code><code>VITE_SUPABASE_ANON_KEY</code></div></section></main>; }

function todayInBogota(): string {
  const parts = new Intl.DateTimeFormat('en-US', { timeZone: 'America/Bogota', year: 'numeric', month: '2-digit', day: '2-digit' }).formatToParts(new Date());
  const value = (type: Intl.DateTimeFormatPartTypes) => parts.find((part) => part.type === type)?.value ?? '';
  return `${value('year')}-${value('month')}-${value('day')}`;
}

function AuthScreen({ mode, setMode, onSubmit, onRecover, loading, error, notice }: { mode: 'in' | 'up'; setMode: (mode: 'in' | 'up') => void; onSubmit: (event: FormEvent<HTMLFormElement>) => void; onRecover: () => void; loading: boolean; error: string; notice: string }) {
  return <main className="auth-layout"><section className="auth-brand"><a className="brand large" href="#inicio"><span className="brand-mark">E</span><span>ENVAX <b>Pay</b></span></a><div><p className="eyebrow light">TU DINERO, MÁS CLARO</p><h1>Todo en orden.<br />A tu manera.</h1><p>Registrá pagos y obligaciones con claridad, desde un solo lugar.</p></div><span className="auth-decoration" aria-hidden="true">E</span></section>
    <section className="auth-side"><form className="auth-card" onSubmit={onSubmit}><p className="eyebrow">{mode === 'in' ? 'QUÉ BUENO VERTE' : 'EMPECEMOS'}</p><h2>{mode === 'in' ? 'Ingresá a tu cuenta' : 'Creá tu cuenta'}</h2><p className="muted">{mode === 'in' ? 'Usá tu correo y contraseña para continuar.' : 'Te vamos a enviar un correo para confirmar tu cuenta.'}</p>
      {error && <div role="alert" className="alert error">{error}</div>}{notice && <div role="status" className="alert success">{notice}</div>}
      {mode === 'up' && <label>Nombre completo<input name="fullName" autoComplete="name" required minLength={2} maxLength={120} /></label>}<label>Correo electrónico<input name="email" type="email" autoComplete="email" required maxLength={254} /></label><label>Contraseña<input name="password" type="password" autoComplete={mode === 'in' ? 'current-password' : 'new-password'} required minLength={8} maxLength={128} /></label><button className="button primary full" disabled={loading}>{loading ? 'Un momento…' : mode === 'in' ? 'Ingresar' : 'Crear cuenta'}</button>
      {mode === 'in' && <button type="button" className="text-button recovery-link" onClick={onRecover}>¿Olvidaste la contraseña?</button>}
      <p className="switch-auth">{mode === 'in' ? '¿Todavía no tenés cuenta?' : '¿Ya tenés una cuenta?'} <button type="button" className="text-button" onClick={() => setMode(mode === 'in' ? 'up' : 'in')}>{mode === 'in' ? 'Crear cuenta' : 'Ingresar'}</button></p>
    </form><p className="auth-foot">Tus datos se guardan en el espacio financiero que elijas.</p></section></main>;
}

function WorkspaceSetup({ onSubmit, loading, onCancel }: { onSubmit: (event: FormEvent<HTMLFormElement>) => void; loading: boolean; onCancel?: () => void }) { return <section className="panel setup-panel"><div className="setup-mark">01</div><p className="eyebrow">PRIMER PASO</p><h2>Creá tu espacio financiero</h2><p className="muted">Puede ser personal, familiar o para tu negocio. No vamos a cargar datos de ejemplo.</p><form className="setup-form" onSubmit={onSubmit}><label>Nombre del espacio<input name="name" required maxLength={120} placeholder="Ej. Mis finanzas" /></label><label>Tipo<select name="kind"><option value="personal">Personal</option><option value="family">Familiar</option><option value="business">Negocio</option></select></label><button className="button primary" disabled={loading}>Crear espacio</button>{onCancel && <button type="button" className="button quiet" onClick={onCancel}>Cancelar</button>}</form></section>; }
function Stat({ label, value, hint }: { label: string; value: string; hint: string }) { return <article className="stat-card"><span>{label}</span><strong>{value}</strong><small>{hint}</small></article>; }
function PanelTitle({ title, subtitle, action, onAction }: { title: string; subtitle?: string; action?: string; onAction?: () => void }) { return <div className="panel-title"><div><h2>{title}</h2>{subtitle && <p>{subtitle}</p>}</div>{action && onAction && <button className="text-button" onClick={onAction}>{action} →</button>}</div>; }
function Empty({ text }: { text: string }) { return <div className="empty"><span className="empty-mark" aria-hidden="true">—</span><p>{text}</p></div>; }
function ObligationList({ items, categories }: { items: Obligation[]; categories: Category[] }) { return <div className="list">{items.map((item) => <div className="list-row" key={item.id}><span className={item.direction === 'receivable' ? 'row-icon green' : 'row-icon blue'}>{item.direction === 'receivable' ? '↙' : '↗'}</span><div className="row-main"><strong>{item.direction === 'receivable' ? 'Por cobrar' : 'Por pagar'} · {formatCurrency(item.amount_minor, item.currency)}</strong><small>{categories.find((category) => category.category_id === item.category_id)?.name ?? 'Sin categoría'} · Vence {item.due_date || 'sin fecha'} · Pagado {formatCurrency(item.paid_minor, item.currency)}</small></div><div className="row-end"><strong>{formatCurrency(item.balance_minor, item.currency)}</strong><span className={item.payment_status === 'paid' ? 'status-pill paid' : 'status-pill'}>{paymentStatus(item.payment_status)}</span></div></div>)}</div>; }
function InstallmentScheduleList({ rows }: { rows: InstallmentScheduleRow[] }) {
  const schedules = new Map<string, InstallmentScheduleRow[]>();
  for (const row of rows) schedules.set(row.schedule_id, [...(schedules.get(row.schedule_id) ?? []), row]);
  return <div className="installment-schedules">{[...schedules.entries()].map(([scheduleId, installments]) => {
    const first = installments[0];
    const title = first.reference?.trim() || `Obligación ${first.obligation_id.slice(0, 8)}`;
    return <article className="installment-schedule" key={scheduleId}>
      <header><div><strong>{title}</strong><small>{first.direction === 'receivable' ? 'Por cobrar' : 'Por pagar'} · {first.currency}</small></div><small>{installments.length} {installments.length === 1 ? 'cuota' : 'cuotas'}</small></header>
      <div className="list">{[...installments].sort((a, b) => a.installment_number - b.installment_number).map((item) => {
        const status = ({ pending: 'Pendiente', partial: 'Pago parcial', paid: 'Pagada', overdue: 'Vencida' } as Record<string, string>)[item.status] ?? 'Estado desconocido';
        return <div className="list-row installment-schedule-row" key={`${item.schedule_id}-${item.installment_number}`}>
          <div className="row-main"><strong>Cuota {item.installment_number} · vence {item.due_date}</strong><small>Pagado {formatCurrency(item.paid_minor, item.currency)} · saldo {formatCurrency(item.balance_minor, item.currency)}</small></div>
          <div className="row-end"><strong>{formatCurrency(item.amount_minor, item.currency)}</strong><span className={`status-pill${item.status === 'paid' ? ' paid' : ''}`}>{status}</span></div>
        </div>;
      })}</div>
    </article>;
  })}</div>;
}
function PaymentList({ items, accounts, categories }: { items: Payment[]; accounts: Account[]; categories: Category[] }) { return <div className="list">{items.map((item) => <div className="list-row" key={item.id}><span className={item.direction === 'in' ? 'row-icon green' : 'row-icon blue'}>{item.direction === 'in' ? '+' : '−'}</span><div className="row-main"><strong>{item.direction === 'in' ? 'Ingreso' : 'Egreso'} · {item.method}</strong><small>{accounts.find((a) => a.id === item.account_id)?.label ?? 'Cuenta'} · {categories.find((category) => category.category_id === item.category_id)?.name ?? 'Sin categoría'} · {new Date(item.occurred_at).toLocaleDateString('es-CO')}</small></div><div className="row-end"><strong>{formatCurrency(item.amount_minor, item.currency)}</strong>{item.unapplied_minor !== null && BigInt(item.unapplied_minor) > 0n && <span className="status-pill">{formatCurrency(item.unapplied_minor, item.currency)} sin aplicar</span>}{item.unapplied_minor === null && <span className="status-pill">Saldo no disponible</span>}</div></div>)}</div>; }
function OperationList({ items, counterparties, categories }: { items: Operation[]; counterparties: Counterparty[]; categories: Category[] }) { return <div className="list">{items.map((item) => <div className="list-row" key={item.id}><span className="row-icon">{item.kind === 'order' ? '□' : '↔'}</span><div className="row-main"><strong>{operationKindLabel(item.kind)}{item.external_ref ? ` · ${item.external_ref}` : ''}</strong><small>{item.counterparty_id ? counterparties.find((party) => party.counterparty_id === item.counterparty_id)?.name ?? 'Tercero histórico' : 'Sin tercero'} · {categories.find((category) => category.category_id === item.category_id)?.name ?? 'Sin categoría'} · {item.condition === 'credit' ? 'Crédito' : item.condition === 'prepaid' ? 'Anticipado' : 'Contado'} · {new Date(item.created_at).toLocaleDateString('es-CO')}</small></div><div className="row-end"><strong>{item.amount_minor == null || !item.currency ? 'Importe sin registrar' : formatCurrency(item.amount_minor, item.currency)}</strong><span className="status-pill">{item.status ?? 'Histórica'}</span></div></div>)}</div>; }
function PostingList({ items, accounts }: { items: Posting[]; accounts: Account[] }) { return <div className="list">{items.map((item) => { const debit = BigInt(item.debit_minor); const credit = BigInt(item.credit_minor); const amount = debit !== 0n ? debit : credit; return <div className="list-row" key={`${item.movement_id}-${item.ledger_account}`}><span className="row-icon">{item.movement_type === 'internal_transfer' ? '⇄' : '↔'}</span><div className="row-main"><strong>{item.movement_type === 'internal_transfer' ? 'Traslado interno' : 'Movimiento de pago'}</strong><small>{accounts.find((a) => a.id === item.account_id)?.label ?? 'Contrapartida'} · {new Date(item.occurred_at).toLocaleString('es-CO')}</small></div><div className="row-end"><strong>{formatCurrency(amount, item.currency)}</strong><small>{debit !== 0n ? 'Débito' : 'Crédito'}</small></div></div>; })}</div>; }
