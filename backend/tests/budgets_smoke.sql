-- Disposable local Supabase database only; never use production data.
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.cashier', :'cashier_id', true);
select set_config('test.outsider', :'outsider_id', true);
set local role authenticated;

do $$
<<budget_test>>
declare
 w uuid; other_w uuid; expense_category uuid; income_category uuid; account_id uuid;
 budget_id uuid; payment_id uuid; retry_id uuid; month_start date;
 current_actual numeric; blocked boolean;
 budget_key uuid:=gen_random_uuid(); payment_key uuid:=gen_random_uuid();
begin
 w:=public.envax_create_workspace('Budget smoke','business');
 other_w:=public.envax_create_workspace('Other budget workspace','business');
 expense_category:=public.envax_create_category(w,'Mercancía','expense',gen_random_uuid());
 income_category:=public.envax_create_category(w,'Ventas','income',gen_random_uuid());
 account_id:=public.envax_create_account(w,'Budget cash','cash');
 month_start:=date_trunc('month',timezone('America/Bogota',now()))::date;

 budget_id:=public.envax_create_budget(w,expense_category,month_start,1000000,'COP',budget_key);
 if public.envax_create_budget(w,expense_category,month_start,1000000,'COP',budget_key)<>budget_id then
  raise exception 'BUDGET_IDEMPOTENCY_FAILED';
 end if;
 blocked:=false;
 begin perform public.envax_create_budget(w,expense_category,month_start,2000000,'COP',budget_key);
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'BUDGET_PAYLOAD_CONFLICT_NOT_BLOCKED'; end if;
 blocked:=false;
 begin perform public.envax_create_budget(w,expense_category,month_start,1000000,'COP',gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'BUDGET_MONTH_EXISTS' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'DUPLICATE_MONTH_BUDGET_ALLOWED'; end if;
 blocked:=false;
 begin perform public.envax_create_budget(w,income_category,month_start,1000000,'COP',gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'BUDGET_CATEGORY_NOT_EXPENSE' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'INCOME_CATEGORY_BUDGET_ALLOWED'; end if;
 blocked:=false;
 begin perform public.envax_create_budget(w,expense_category,month_start,0,'COP',gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'INVALID_BUDGET' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'ZERO_BUDGET_ALLOWED'; end if;

 payment_id:=public.envax_record_payment(w,account_id,'out','cash',250000,'COP',
  (month_start+10)::timestamp at time zone 'America/Bogota',payment_key,'[]',expense_category);
 if public.envax_create_budget(w,expense_category,month_start,1000000,'COP',budget_key)<>budget_id then
  raise exception 'BUDGET_RETRY_AFTER_SPEND_FAILED';
 end if;
 select b.actual_minor into current_actual from public.envax_list_budgets(w) b
 where b.budget_id=budget_test.budget_id;
 if current_actual<>250000 then raise exception 'BUDGET_ACTUAL_MISSING_OR_WRONG'; end if;

 -- A reversal reduces net cash expense, without rewriting the payment.
 perform public.envax_reverse_payment(w,payment_id,50000,'[]',gen_random_uuid(),'budget test reversal');
 select b.actual_minor into current_actual from public.envax_list_budgets(w) b
 where b.budget_id=budget_test.budget_id;
 if current_actual<>200000 then raise exception 'REVERSED_SPEND_NOT_NETTED'; end if;

 perform public.envax_update_budget(w,budget_id,1200000);
 if not exists(select 1 from public.envax_list_budgets(w) b
   where b.budget_id=budget_test.budget_id and b.limit_minor=1200000 and b.actual_minor=200000) then
  raise exception 'BUDGET_UPDATE_OR_LIST_FAILED';
 end if;
 blocked:=false;
 begin perform public.envax_update_budget(w,budget_id,0);
 exception when raise_exception then if sqlerrm<>'INVALID_BUDGET' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'ZERO_BUDGET_UPDATE_ALLOWED'; end if;
 if (select count(*) from public.envax_list_budgets(other_w))<>0 then raise exception 'CROSS_WORKSPACE_BUDGET_VISIBLE'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 blocked:=false;
 begin perform public.envax_create_budget(w,expense_category,month_start,100,'COP',gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'CASHIER_BUDGET_CREATE_ALLOWED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 blocked:=false;
 begin perform public.envax_list_budgets(w);
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OUTSIDER_BUDGET_LIST_ALLOWED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 if (select count(*) from envax.audit_event where workspace_id=w and action in ('budget.created','budget.updated'))<>2 then
  raise exception 'BUDGET_AUDIT_MISSING_OR_DUPLICATED';
 end if;
end $$;
rollback;
