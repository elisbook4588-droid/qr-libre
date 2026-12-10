-- Disposable local PostgreSQL/Supabase database only; never use production data.
-- Run by backend/tests/run-local.ps1 after all migrations.
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.cashier', :'cashier_id', true);
select set_config('test.outsider', :'outsider_id', true);
set local role authenticated;

do $$
declare
 w uuid; other_w uuid; income_cat uuid; expense_cat uuid; both_cat uuid; other_cat uuid;
 op uuid; ob uuid; op_retry uuid; legacy_op uuid; ob_retry uuid; payment_id uuid; retry_payment uuid;
 account_id uuid; invitation_id uuid; invitation_token text; key uuid:=gen_random_uuid();
 op_key uuid:=gen_random_uuid(); ob_key uuid:=gen_random_uuid(); pay_key uuid:=gen_random_uuid();
 blocked boolean; category_count integer;
begin
 w:=public.envax_create_workspace('Categories smoke','business');
 other_w:=public.envax_create_workspace('Other category workspace','business');
 select i.invitation_id,i.invitation_token into invitation_id,invitation_token
 from public.envax_create_invitation(w,'envax-cashier-test@example.invalid','cashier') i;
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 perform public.envax_accept_invitation(invitation_id,invitation_token);
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);

 income_cat:=public.envax_create_category(w,'Ventas','income',key);
 if public.envax_create_category(w,'Ventas','income',key)<>income_cat then raise exception 'CATEGORY_IDEMPOTENCY_FAILED'; end if;
 blocked:=false;
 begin perform public.envax_create_category(w,'Otra','income',key);
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'CATEGORY_KEY_CONFLICT_NOT_BLOCKED'; end if;
 expense_cat:=public.envax_create_category(w,'Gastos','expense',gen_random_uuid());
 both_cat:=public.envax_create_category(w,'Mixta','both',gen_random_uuid());
 other_cat:=public.envax_create_category(other_w,'Remota','both',gen_random_uuid());
 if (select count(*) from public.envax_list_categories(w))<>3 then raise exception 'CATEGORY_LIST_SCOPE_FAILED'; end if;

 op:=public.envax_record_operation(w,'sale',24000,'COP','in','cash','CAT-OP',null,'completed',op_key,income_cat);
 if public.envax_record_operation(w,'sale',24000,'COP','in','cash','CAT-OP',null,'completed',op_key,income_cat)<>op then raise exception 'CATEGORY_OPERATION_RETRY_FAILED'; end if;
 blocked:=false;
 begin perform public.envax_record_operation(w,'sale',24000,'COP','in','cash','CAT-OP',null,'completed',op_key,both_cat);
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'CATEGORY_OPERATION_PAYLOAD_CONFLICT_NOT_BLOCKED'; end if;
 if not exists(select 1 from public.envax_list_operations(w,50,null,null) where id=op and category_id=income_cat) then raise exception 'OPERATION_CATEGORY_NOT_LISTED'; end if;

 ob:=public.envax_create_obligation(w,'sale','credit','receivable',33000,'COP',current_date+10,'CAT-OB',ob_key,income_cat);
 if public.envax_create_obligation(w,'sale','credit','receivable',33000,'COP',current_date+10,'CAT-OB',ob_key,income_cat)<>ob then raise exception 'CATEGORY_OBLIGATION_RETRY_FAILED'; end if;
 blocked:=false;
 begin perform public.envax_create_obligation(w,'sale','credit','receivable',33000,'COP',current_date+10,'CAT-OB',ob_key,both_cat);
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'CATEGORY_OBLIGATION_PAYLOAD_CONFLICT_NOT_BLOCKED'; end if;
 if not exists(select 1 from public.envax_obligation_balances(w) where id=ob and category_id=income_cat) then raise exception 'OBLIGATION_BALANCE_CATEGORY_MISSING'; end if;

 legacy_op:=public.envax_record_operation(w,'expense',700,'COP','out','cash',null,null,'open',gen_random_uuid());
 if not exists(select 1 from public.envax_list_operations(w,50,null,null) where id=legacy_op and category_id is null) then raise exception 'NULL_OPERATION_CATEGORY_CHANGED'; end if;
 ob_retry:=public.envax_create_obligation(w,'sale','credit','receivable',900,'COP',current_date+1,'LEGACY-CAT',gen_random_uuid());
 if not exists(select 1 from public.envax_obligation_balances(w) where id=ob_retry and category_id is null) then raise exception 'NULL_OBLIGATION_CATEGORY_CHANGED'; end if;

 account_id:=public.envax_create_account(w,'Category cash','cash');
 payment_id:=public.envax_record_payment(w,account_id,'in','cash',1000,'COP',now(),pay_key,
  jsonb_build_array(jsonb_build_object('obligation_id',ob,'amount_minor',1000)),both_cat);
 retry_payment:=public.envax_record_payment(w,account_id,'in','cash',1000,'COP',now(),pay_key,
  jsonb_build_array(jsonb_build_object('obligation_id',ob,'amount_minor',1000)),both_cat);
 if payment_id<>retry_payment then raise exception 'CATEGORY_PAYMENT_RETRY_FAILED'; end if;
 blocked:=false;
 begin perform public.envax_record_payment(w,account_id,'in','cash',1000,'COP',now(),pay_key,
  jsonb_build_array(jsonb_build_object('obligation_id',ob,'amount_minor',1000)),income_cat);
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'CATEGORY_PAYMENT_PAYLOAD_CONFLICT_NOT_BLOCKED'; end if;
 if not exists(select 1 from public.envax_list_payments(w,50,null,null) where id=payment_id and category_id=both_cat) then raise exception 'PAYMENT_CATEGORY_NOT_LISTED'; end if;

 -- Legacy retries omit category and must continue to match the historic payload shape.
 key:=gen_random_uuid();
 legacy_op:=public.envax_record_operation(w,'sale',1500,'COP','in','cash','LEGACY-RETRY',null,'open',key);
 if public.envax_record_operation(w,'sale',1500,'COP','in','cash','LEGACY-RETRY',null,'open',key,null)<>legacy_op then raise exception 'LEGACY_OPERATION_RETRY_CHANGED'; end if;
 key:=gen_random_uuid();
 ob_retry:=public.envax_create_obligation(w,'sale','credit','receivable',1500,'COP',current_date+2,'LEGACY-RETRY',key);
 if public.envax_create_obligation(w,'sale','credit','receivable',1500,'COP',current_date+2,'LEGACY-RETRY',key,null)<>ob_retry then raise exception 'LEGACY_OBLIGATION_RETRY_CHANGED'; end if;
 key:=gen_random_uuid();
 payment_id:=public.envax_record_payment(w,account_id,'in','cash',10,'COP',now(),key,'[]');
 if public.envax_record_payment(w,account_id,'in','cash',10,'COP',now(),key,'[]',null)<>payment_id then raise exception 'LEGACY_PAYMENT_RETRY_CHANGED'; end if;

 -- SQL constraints/triggers enforce category workspace, active state and operation direction.
 blocked:=false;
 begin perform public.envax_record_operation(w,'expense',1,'COP','out','cash',null,null,'open',gen_random_uuid(),income_cat);
 exception when raise_exception then if sqlerrm<>'CATEGORY_DIRECTION_MISMATCH' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'WRONG_DIRECTION_OPERATION_ALLOWED'; end if;
 blocked:=false;
 begin perform public.envax_record_operation(w,'sale',1,'COP','in','cash',null,null,'open',gen_random_uuid(),other_cat);
 exception when foreign_key_violation then blocked:=true; end;
 if not blocked then raise exception 'CROSS_WORKSPACE_CATEGORY_ALLOWED'; end if;
 blocked:=false;
 begin perform public.envax_create_obligation(w,'sale','credit','receivable',1,'COP',current_date,null,gen_random_uuid(),expense_cat);
 exception when raise_exception then if sqlerrm<>'CATEGORY_DIRECTION_MISMATCH' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'WRONG_DIRECTION_OBLIGATION_ALLOWED'; end if;

 perform public.envax_deactivate_category(w,income_cat);
 if exists(select 1 from public.envax_list_categories(w) where category_id=income_cat and active) then raise exception 'CATEGORY_DEACTIVATION_FAILED'; end if;
 if not exists(select 1 from public.envax_obligation_balances(w) where id=ob and category_id=income_cat) then raise exception 'DEACTIVATED_CATEGORY_HISTORY_LOST'; end if;
 blocked:=false;
 begin perform public.envax_record_operation(w,'sale',1,'COP','in','cash',null,null,'open',gen_random_uuid(),income_cat);
 exception when raise_exception then if sqlerrm<>'CATEGORY_INACTIVE' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'INACTIVE_CATEGORY_WRITE_ALLOWED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 if public.envax_create_category(w,'Caja','both',gen_random_uuid()) is null then raise exception 'CASHIER_CATEGORY_CREATE_FAILED'; end if;
 blocked:=false;
 begin perform public.envax_deactivate_category(w,expense_cat);
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'CASHIER_CATEGORY_DEACTIVATION_ALLOWED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 blocked:=false;
 begin perform public.envax_list_categories(w);
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OUTSIDER_CATEGORY_READ_ALLOWED'; end if;
 blocked:=false;
 begin perform public.envax_create_category(w,'Intruder','both',gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OUTSIDER_CATEGORY_CREATE_ALLOWED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 if (select count(*) from envax.audit_event where workspace_id=w and action in ('category.created','category.deactivated'))<>5 then
  raise exception 'CATEGORY_AUDIT_MISSING_OR_DUPLICATED';
 end if;
end $$;
rollback;
