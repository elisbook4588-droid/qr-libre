-- Run ONLY against a disposable Supabase local/test database after migrations.
-- psql -v ON_ERROR_STOP=1 -f backend/tests/finance_smoke.sql
-- Set up test users via Supabase Auth admin in the disposable project first.
-- Supply IDs with psql -v owner_id=... -v cashier_id=... -v outsider_id=...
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
declare w uuid; private_w uuid; a uuid; bank uuid; private_a uuid; o uuid; o2 uuid; p uuid; r uuid; k uuid:=gen_random_uuid(); ts timestamptz:=now(); payload jsonb; b numeric; blocked boolean:=false;
begin
 w:=public.envax_create_workspace('Test business','business');
 private_w:=public.envax_create_workspace('Test private','personal');
 a:=public.envax_create_account(w,'Till','cash');
 bank:=public.envax_create_account(w,'Bank','bank');
 private_a:=public.envax_create_account(private_w,'Private bank','bank');
 o:=public.envax_create_obligation(w,'sale','credit','receivable',50000000,'COP',current_date+30,'A7-TEST',gen_random_uuid());
 o2:=public.envax_create_obligation(w,'sale','credit','receivable',10000000,'COP',current_date+30,'A7-TEST2',gen_random_uuid());
 perform pg_temp.test_invite_member(w,current_setting('test.cashier')::uuid,'cashier');
 perform public.envax_grant_account(w,a,current_setting('test.cashier')::uuid,true);
 payload:=jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',20000000));
 p:=public.envax_record_payment(w,a,'in','cash',20000000,'COP',ts,k,payload);
 r:=public.envax_record_payment(w,a,'in','cash',20000000,'COP',ts,k,payload);
 if p<>r then raise exception 'IDEMPOTENCY_FAILED'; end if;
 select balance_minor into b from public.envax_obligation_balances(w) where id=o;
 if b is distinct from 30000000 then raise exception 'PARTIAL_BALANCE_FAILED'; end if;
 perform public.envax_record_payment(w,bank,'in','transfer',40000000,'COP',ts,gen_random_uuid(),jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',30000000),jsonb_build_object('obligation_id',o2,'amount_minor',10000000)));
 if exists(select 1 from public.envax_obligation_balances(w) where payment_status<>'paid') then raise exception 'MIXED_GROUPED_FAILED'; end if;
 begin
  perform public.envax_record_payment(w,a,'in','cash',1,'COP',ts,gen_random_uuid(),jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',1)));
 exception when raise_exception then
  if sqlerrm<>'OBLIGATION_OVERPAYMENT' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'OVERPAYMENT_NOT_BLOCKED'; end if;
 if exists(select 1 from envax.cash_posting where workspace_id=w group by payment_id,currency having sum(debit_minor)<>sum(credit_minor)) then raise exception 'UNBALANCED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 if exists(select 1 from envax.account where id in (private_a,bank)) then raise exception 'ACCOUNT_LEAK'; end if;
 if exists(select 1 from envax.payment where account_id=bank) then raise exception 'PAYMENT_LEAK'; end if;
 if not exists(select 1 from envax.account where id=a) then raise exception 'ALLOWED_ACCOUNT_HIDDEN'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 if exists(select 1 from envax.workspace where id in (w,private_w)) then raise exception 'WORKSPACE_LEAK'; end if;
 blocked:=false;
 begin
  perform public.envax_record_payment(w,a,'in','cash',1,'COP',ts,gen_random_uuid(),'[]');
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'UNAUTHORIZED_WRITE'; end if;
end $$;
rollback;
