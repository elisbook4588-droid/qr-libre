-- Disposable local Supabase database only. Never use production financial data.
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
set local role authenticated;
do $$
declare
 w uuid; cash_account uuid; expense_category uuid; payable uuid; payment_id uuid; deposit_id uuid;
 v_budget_id uuid; v_schedule_id uuid; row_json jsonb; huge constant text:='9007199254740993';
 month_start date:=date_trunc('month',(now() at time zone 'America/Bogota'))::date;
begin
 w:=public.envax_create_workspace('Monetary precision smoke','business');
 cash_account:=public.envax_create_account(w,'Precision cash','cash');
 perform public.envax_record_opening_balance(w,cash_account,9007199254740991,'COP',now()-interval '1 day',gen_random_uuid());
 expense_category:=public.envax_create_category(w,'Precision expense','expense',gen_random_uuid());
 payable:=public.envax_create_obligation(w,'purchase','credit','payable',9007199254740993,'COP',current_date+10,
  'PRECISION-AP',gen_random_uuid(),expense_category);
 payment_id:=public.envax_record_payment(w,cash_account,'out','cash',2,'COP',now(),gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('obligation_id',payable,'amount_minor',2)),expense_category);
 deposit_id:=public.envax_record_payment(w,cash_account,'in','cash',4,'COP',now(),gen_random_uuid(),'[]');
 v_budget_id:=public.envax_create_budget(w,expense_category,month_start,9007199254740993,'COP',gen_random_uuid());
 v_schedule_id:=public.envax_create_installment_schedule(w,payable,
  jsonb_build_array(jsonb_build_object('due_date',(current_date+5)::text,'amount_minor',9007199254740993)),gen_random_uuid());

 select to_jsonb(b) into row_json from public.envax_list_account_balances(w) b where b.account_id=cash_account;
 if row_json->>'balance_minor' is distinct from huge then
  raise exception 'AGGREGATED_ACCOUNT_BALANCE_NOT_EXACT_TEXT: %',row_json->>'balance_minor';
 end if;
 if jsonb_typeof(row_json->'opening_minor') is distinct from 'string'
  or jsonb_typeof(row_json->'balance_minor') is distinct from 'string' then
  raise exception 'ACCOUNT_BALANCE_MONEY_FIELDS_NOT_STRINGS';
 end if;

 select to_jsonb(o) into row_json from public.envax_list_operations(w,50,null,null) o
 where o.id=(select op.id from envax.operation op join envax.obligation ob
  on ob.workspace_id=op.workspace_id and ob.operation_id=op.id where ob.id=payable);
 if row_json->>'amount_minor' is distinct from huge or jsonb_typeof(row_json->'amount_minor')<>'string' then
  raise exception 'OPERATION_AMOUNT_NOT_EXACT_DECIMAL_STRING';
 end if;

 select to_jsonb(b) into row_json from public.envax_obligation_balances(w) b where b.id=payable;
 if row_json->>'amount_minor' is distinct from huge or row_json->>'paid_minor' is distinct from '2'
  or row_json->>'balance_minor' is distinct from '9007199254740991'
  or jsonb_typeof(row_json->'amount_minor')<>'string'
  or jsonb_typeof(row_json->'paid_minor')<>'string'
  or jsonb_typeof(row_json->'balance_minor')<>'string' then
  raise exception 'OBLIGATION_MONEY_FIELDS_NOT_EXACT_DECIMAL_STRINGS: %',row_json;
 end if;

 select to_jsonb(p) into row_json from public.envax_list_payments(w,50,null,null) p where p.id=payment_id;
 if row_json->>'amount_minor'<>'2' or row_json->>'unapplied_minor'<>'0'
  or jsonb_typeof(row_json->'amount_minor')<>'string'
  or jsonb_typeof(row_json->'unapplied_minor')<>'string' then
  raise exception 'PAYMENT_MONEY_FIELDS_NOT_DECIMAL_STRINGS: %',row_json;
 end if;

 select to_jsonb(p) into row_json from public.envax_list_account_postings(w,100) p
 where p.movement_id=payment_id and p.account_id=cash_account limit 1;
 if row_json is null or jsonb_typeof(row_json->'debit_minor')<>'string'
  or jsonb_typeof(row_json->'credit_minor')<>'string' then
  raise exception 'POSTING_MONEY_FIELDS_NOT_DECIMAL_STRINGS: %',row_json;
 end if;

 select to_jsonb(b) into row_json from public.envax_list_budgets(w) b where b.budget_id=v_budget_id;
 if row_json->>'limit_minor' is distinct from huge or row_json->>'actual_minor'<>'2'
  or row_json->>'remaining_minor'<>'9007199254740991'
  or jsonb_typeof(row_json->'limit_minor')<>'string'
  or jsonb_typeof(row_json->'actual_minor')<>'string'
  or jsonb_typeof(row_json->'remaining_minor')<>'string' then
  raise exception 'BUDGET_MONEY_FIELDS_NOT_EXACT_DECIMAL_STRINGS: %',row_json;
 end if;

 select to_jsonb(i) into row_json from public.envax_list_installment_schedules(w) i
 where i.schedule_id=v_schedule_id;
 if row_json->>'amount_minor' is distinct from huge or row_json->>'paid_minor'<>'2'
  or row_json->>'balance_minor'<>'9007199254740991'
  or jsonb_typeof(row_json->'amount_minor')<>'string'
  or jsonb_typeof(row_json->'paid_minor')<>'string'
  or jsonb_typeof(row_json->'balance_minor')<>'string' then
  raise exception 'INSTALLMENT_MONEY_FIELDS_NOT_EXACT_DECIMAL_STRINGS: %',row_json;
 end if;
end $$;
rollback;
