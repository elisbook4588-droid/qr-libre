-- Disposable local Supabase database only.
-- psql -v ON_ERROR_STOP=1 -v owner_id=<uuid> -f backend/tests/internal_transfer_smoke.sql
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.cashier', :'cashier_id', true);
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
declare
 w uuid; cash_account uuid; bank_account uuid; obligation_id uuid; transfer_id uuid;
 posting_count integer; debit_total numeric; credit_total numeric;
begin
 w:=public.envax_create_workspace('Internal transfer test','business');
 cash_account:=public.envax_create_account(w,'Till','cash');
 bank_account:=public.envax_create_account(w,'Bank','bank');
 obligation_id:=public.envax_create_obligation(w,'purchase','credit','payable',900000,'COP',current_date+14,'FC-TRANSFER-TEST',gen_random_uuid());

 transfer_id:=public.envax_record_internal_transfer(
  w,bank_account,cash_account,250000,'COP',now(),gen_random_uuid()
 );

 select count(*),sum(debit_minor),sum(credit_minor)
 into posting_count,debit_total,credit_total
 from envax.account_posting
 where workspace_id=w and movement_id=transfer_id and movement_type='internal_transfer';
 if posting_count<>2 or debit_total<>250000 or credit_total<>250000 then
  raise exception 'TRANSFER_POSTING_UNBALANCED';
 end if;
 if exists(select 1 from envax.payment where workspace_id=w) then
  raise exception 'TRANSFER_MUST_NOT_CREATE_PAYMENT';
 end if;
 if (select payment_status from public.envax_obligation_balances(w) where id=obligation_id)<>'pending' then
  raise exception 'TRANSFER_MUST_NOT_SETTLE_OBLIGATION';
 end if;
end $$;

select set_config('request.jwt.claim.sub', :'owner_id', true);
do $$
declare
 w uuid; source_account uuid; destination_account uuid; euro_account uuid;
 transfer_id uuid; retry_id uuid; request_key uuid:=gen_random_uuid(); happened_at timestamptz:=now();
 blocked boolean:=false; visible_count integer;
begin
 w:=public.envax_create_workspace('Transfer permission test','business');
 source_account:=public.envax_create_account(w,'Source bank','bank');
 destination_account:=public.envax_create_account(w,'Destination wallet','wallet');
 euro_account:=public.envax_create_account(w,'Euro account','bank','EUR');
 perform pg_temp.test_invite_member(w,current_setting('test.cashier')::uuid,'cashier');
 perform public.envax_grant_account(w,source_account,current_setting('test.cashier')::uuid,true);

 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 begin
  perform public.envax_record_internal_transfer(w,source_account,destination_account,50000,'COP',happened_at,request_key);
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  blocked:=true;
 end;
 if not blocked then raise exception 'DESTINATION_ACCOUNT_ACCESS_NOT_REQUIRED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_grant_account(w,destination_account,current_setting('test.cashier')::uuid,true);
 blocked:=false;
 begin
  perform public.envax_record_internal_transfer(w,source_account,euro_account,50000,'COP',happened_at,gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'ACCOUNT_OR_CURRENCY_MISMATCH' then raise; end if;
  blocked:=true;
 end;
 if not blocked then raise exception 'CROSS_CURRENCY_TRANSFER_NOT_BLOCKED'; end if;
 blocked:=false;
 begin
  perform public.envax_record_internal_transfer(w,source_account,source_account,50000,'COP',happened_at,gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'INVALID_TRANSFER_ACCOUNTS' then raise; end if;
  blocked:=true;
 end;
 if not blocked then raise exception 'SAME_ACCOUNT_TRANSFER_NOT_BLOCKED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 transfer_id:=public.envax_record_internal_transfer(w,source_account,destination_account,50000,'COP',happened_at,request_key);
 retry_id:=public.envax_record_internal_transfer(w,source_account,destination_account,50000,'COP',happened_at,request_key);
 if transfer_id<>retry_id then raise exception 'IDEMPOTENT_RETRY_CREATED_DUPLICATE'; end if;
 blocked:=false;
 begin
  perform public.envax_record_internal_transfer(w,source_account,destination_account,60000,'COP',happened_at,request_key);
 exception when raise_exception then
  if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if;
  blocked:=true;
 end;
 if not blocked then raise exception 'IDEMPOTENCY_PAYLOAD_CONFLICT_NOT_BLOCKED'; end if;
 select count(*) into visible_count from envax.account_posting where workspace_id=w and movement_id=transfer_id;
 if visible_count<>2 then raise exception 'AUTHORIZED_MEMBER_CANNOT_READ_TRANSFER'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_revoke_account(w,destination_account,current_setting('test.cashier')::uuid);
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 select count(*) into visible_count from envax.account_posting where workspace_id=w and movement_id=transfer_id;
 if visible_count<>0 then raise exception 'REVOKED_DESTINATION_ACCESS_LEAKED_TRANSFER'; end if;
end $$;
rollback;
