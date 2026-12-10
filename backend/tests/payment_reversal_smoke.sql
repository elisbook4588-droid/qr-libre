-- Disposable local Supabase database only. Never use production banking data.
-- psql -v ON_ERROR_STOP=1 -v owner_id=<uuid> -v cashier_id=<uuid> -v outsider_id=<uuid> -f backend/tests/payment_reversal_smoke.sql
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.cashier', :'cashier_id', true);
select set_config('test.outsider', :'outsider_id', true);
create or replace function pg_temp.test_invite_member(p_workspace uuid,p_user uuid,p_role text)
returns void language plpgsql security definer set search_path='' as $$
declare v_invitation uuid; v_token text; v_email text;
begin
 select u.email into v_email from auth.users u where u.id=p_user;
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 select i.invitation_id,i.invitation_token into v_invitation,v_token
 from public.envax_create_invitation(p_workspace,v_email,p_role) i;
 perform set_config('request.jwt.claim.sub',p_user::text,true);
 perform public.envax_accept_invitation(v_invitation,v_token);
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
end $$;
set local role authenticated;
do $$
<<reversal_test>>
declare
 w uuid; cash_account uuid; bank_account uuid; o uuid; o2 uuid; payment_id uuid; fully_allocated_payment uuid;
 reversal_id uuid; retry_id uuid; key_id uuid:=gen_random_uuid(); at_time timestamptz:=now();
 payload jsonb; amount bigint; balance numeric; unapplied numeric; rejected boolean:=false; matched_key uuid:=gen_random_uuid();
 before_count bigint; debits numeric; credits numeric;
begin
 w:=public.envax_create_workspace('Reversal smoke','business');
 cash_account:=public.envax_create_account(w,'Cash','cash');
 bank_account:=public.envax_create_account(w,'Bank','bank');
 o:=public.envax_create_obligation(w,'sale','credit','receivable',700,'COP',current_date+7,'REV-A',gen_random_uuid());
 o2:=public.envax_create_obligation(w,'sale','credit','receivable',500,'COP',current_date+7,'REV-B',gen_random_uuid());
 perform pg_temp.test_invite_member(w,current_setting('test.cashier')::uuid,'cashier');
 perform public.envax_grant_account(w,cash_account,current_setting('test.cashier')::uuid,true);
 payload:=jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',700));
 payment_id:=public.envax_record_payment(w,cash_account,'in','cash',1000,'COP',at_time,gen_random_uuid(),payload);

 -- Reverse 500 of the receipt, including 200 of its 700 allocation.
 reversal_id:=public.envax_reverse_payment(w,payment_id,500,
  jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',200)),key_id,'partial test');
 retry_id:=public.envax_reverse_payment(w,payment_id,500,
  jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',200)),key_id,'partial test');
 if reversal_id<>retry_id then raise exception 'REVERSAL_RETRY_NOT_IDEMPOTENT'; end if;
 select balance_minor into balance from public.envax_obligation_balances(w) where id=o;
 if balance<>200 then raise exception 'PARTIAL_REVERSAL_OBLIGATION_BALANCE'; end if;
 select unapplied_minor into unapplied from public.envax_list_payments(w) where id=payment_id;
 if unapplied<>0 then raise exception 'PARTIAL_REVERSAL_UNAPPLIED_BALANCE'; end if;
 select count(*) into before_count from envax.payment_reversal r where r.workspace_id=w and r.payment_id=reversal_test.payment_id;
 if before_count<>1 then raise exception 'RETRY_CREATED_DUPLICATE_REVERSAL'; end if;

 -- Same key with another payload must fail; exceeding either remaining payment
 -- or active allocation balance must fail without changing historical rows.
 rejected:=false;
 begin
  perform public.envax_reverse_payment(w,payment_id,500,'[]',key_id,'partial test');
 exception when raise_exception then
  if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; rejected:=true;
 end;
 if not rejected then raise exception 'REVERSAL_IDEMPOTENCY_CONFLICT_NOT_REJECTED'; end if;
 rejected:=false;
 begin
  perform public.envax_reverse_payment(w,payment_id,501,'[]',gen_random_uuid(),'over reverse');
 exception when raise_exception then
  if sqlerrm<>'PAYMENT_OVER_REVERSAL' then raise; end if; rejected:=true;
 end;
 if not rejected then raise exception 'PAYMENT_OVER_REVERSAL_NOT_REJECTED'; end if;
 rejected:=false;
 begin
  perform public.envax_reverse_payment(w,payment_id,1,
   jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',501)),gen_random_uuid(),'over allocation');
 exception when raise_exception then
  if sqlerrm<>'ALLOCATION_OVER_REVERSAL' then raise; end if; rejected:=true;
 end;
 if not rejected then raise exception 'ALLOCATION_OVER_REVERSAL_NOT_REJECTED'; end if;

 -- A payment reversal cannot release more obligation than the cash reversed.
 -- A 50 reversal paired with an 80 allocation reversal must be atomic/no-op.
 fully_allocated_payment:=public.envax_record_payment(w,cash_account,'in','cash',100,'COP',at_time,gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('obligation_id',o2,'amount_minor',100)));
 rejected:=false;
 before_count:=(select count(*) from envax.payment_reversal r where r.workspace_id=w and r.payment_id=fully_allocated_payment);
 begin
  perform public.envax_reverse_payment(w,fully_allocated_payment,50,
   jsonb_build_array(jsonb_build_object('obligation_id',o2,'amount_minor',80)),gen_random_uuid(),'mismatched reversal');
 exception when raise_exception then
  if sqlerrm<>'ALLOCATION_REVERSAL_EXCEEDS_PAYMENT_REVERSAL' then raise; end if; rejected:=true;
 end;
 if not rejected then raise exception 'ALLOCATION_REVERSAL_EXCEEDED_PAYMENT_REVERSAL'; end if;
 if (select count(*) from envax.payment_reversal r where r.workspace_id=w and r.payment_id=fully_allocated_payment)<>before_count
  or exists(select 1 from envax.allocation_reversal ar where ar.workspace_id=w and ar.payment_id=fully_allocated_payment) then
  raise exception 'REJECTED_REVERSAL_MUTATED_HISTORY';
 end if;
 select balance_minor into balance from public.envax_obligation_balances(w) where id=o2;
 if balance<>400 then raise exception 'REJECTED_REVERSAL_MUTATED_OBLIGATION_BALANCE'; end if;
 select unapplied_minor into unapplied from public.envax_list_payments(w) where id=fully_allocated_payment;
 if unapplied<>0 then raise exception 'REJECTED_REVERSAL_MUTATED_UNAPPLIED_BALANCE'; end if;
 reversal_id:=public.envax_reverse_payment(w,fully_allocated_payment,50,
  jsonb_build_array(jsonb_build_object('obligation_id',o2,'amount_minor',50)),matched_key,'matched partial reversal');
 retry_id:=public.envax_reverse_payment(w,fully_allocated_payment,50,
  jsonb_build_array(jsonb_build_object('obligation_id',o2,'amount_minor',50)),matched_key,'matched partial reversal');
 if retry_id<>reversal_id then raise exception 'MATCHED_PARTIAL_REVERSAL_RETRY_NOT_IDEMPOTENT'; end if;
 select balance_minor into balance from public.envax_obligation_balances(w) where id=o2;
 if balance<>450 then raise exception 'MATCHED_PARTIAL_REVERSAL_OBLIGATION_BALANCE'; end if;
 select unapplied_minor into unapplied from public.envax_list_payments(w) where id=fully_allocated_payment;
 if unapplied<>0 then raise exception 'MATCHED_PARTIAL_REVERSAL_UNAPPLIED_BALANCE'; end if;

 -- A reversed allocation cannot be recycled into another obligation.
 rejected:=false;
 begin
  perform public.envax_apply_payment(w,payment_id,gen_random_uuid(),
   jsonb_build_array(jsonb_build_object('obligation_id',o2,'amount_minor',100)));
 exception when raise_exception then
  if sqlerrm<>'PAYMENT_REVERSED_ALLOCATION_CAPACITY' then raise; end if; rejected:=true;
 end;
 if not rejected then raise exception 'REVERSED_FUNDS_REALLOCATED'; end if;

 -- Finish reversing: all remaining active allocation and payment principal.
 perform public.envax_reverse_payment(w,payment_id,500,
  jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',500)),gen_random_uuid(),'full test');
 select balance_minor into balance from public.envax_obligation_balances(w) where id=o;
 if balance<>700 then raise exception 'FULL_REVERSAL_OBLIGATION_BALANCE'; end if;
 select unapplied_minor into unapplied from public.envax_list_payments(w) where id=payment_id;
 if unapplied<>0 then raise exception 'FULL_REVERSAL_UNAPPLIED_BALANCE'; end if;
 if (select p.amount_minor from envax.payment p where p.id=payment_id)<>1000 then raise exception 'PAYMENT_HISTORY_MUTATED'; end if;
 if (select a.amount_minor from envax.allocation a where a.payment_id=reversal_test.payment_id and a.obligation_id=o)<>700 then raise exception 'ALLOCATION_HISTORY_MUTATED'; end if;
 if exists(select 1 from envax.account_posting where workspace_id=w and movement_id in
   (select r.id from envax.payment_reversal r where r.payment_id=reversal_test.payment_id)
   group by movement_id,currency having sum(debit_minor)<>sum(credit_minor)) then raise exception 'REVERSAL_LEDGER_UNBALANCED'; end if;
 select coalesce(sum(debit_minor),0),coalesce(sum(credit_minor),0) into debits,credits
 from envax.account_posting where workspace_id=w and movement_type='payment_reversal'
  and ledger_account='account:'||cash_account::text
  and movement_id in(select r.id from envax.payment_reversal r where r.payment_id=reversal_test.payment_id);
 if debits<>0 or credits<>1000 then raise exception 'RECEIPT_REVERSAL_DIRECTION_INVALID'; end if;
 select coalesce(sum(debit_minor),0),coalesce(sum(credit_minor),0) into debits,credits
 from envax.account_posting where workspace_id=w and movement_type='payment_reversal'
  and ledger_account='payment_clearing'
  and movement_id in(select r.id from envax.payment_reversal r where r.payment_id=reversal_test.payment_id);
 if debits<>1000 or credits<>0 then raise exception 'CLEARING_REVERSAL_DIRECTION_INVALID'; end if;

 -- A member without write permission cannot reverse; a nonmember cannot read totals.
 perform public.envax_revoke_account(w,cash_account,current_setting('test.cashier')::uuid);
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 rejected:=false;
 begin
  perform public.envax_reverse_payment(w,payment_id,1,'[]',gen_random_uuid(),'unauthorized');
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if; rejected:=true;
 end;
 if not rejected then raise exception 'UNAUTHORIZED_REVERSAL_ALLOWED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 rejected:=false;
 begin
  perform public.envax_reverse_payment(w,payment_id,1,'[]',gen_random_uuid(),'outsider');
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if; rejected:=true;
 end;
 if not rejected then raise exception 'OUTSIDER_REVERSAL_ALLOWED'; end if;
end $$;
rollback;
