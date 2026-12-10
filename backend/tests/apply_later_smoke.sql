-- Disposable database only. Same owner_id/cashier_id/outsider_id fixtures as finance_smoke.sql.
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
declare w uuid; a uuid; p uuid; o uuid; k uuid:=gen_random_uuid(); payload jsonb; n numeric; before_n bigint; denied boolean:=false;
begin
 w:=public.envax_create_workspace('Apply later test','business');
 a:=public.envax_create_account(w,'Bank','bank');
 p:=public.envax_record_payment(w,a,'in','transfer',1000000,'COP',now(),gen_random_uuid(),'[]');
 o:=public.envax_create_obligation(w,'sale','cash','receivable',1000000,'COP',null,'A7-LATER',gen_random_uuid());
 payload:=jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',600000));
 perform public.envax_apply_payment(w,p,k,payload);
 perform public.envax_apply_payment(w,p,k,payload);
 select balance_minor into n from public.envax_obligation_balances(w) where id=o;
 if n is distinct from 400000 then raise exception 'RETRY_OR_PARTIAL_FAILED'; end if;
 perform public.envax_apply_payment(w,p,gen_random_uuid(),jsonb_build_array(jsonb_build_object('obligation_id',o,'amount_minor',400000)));
 select count(*) into before_n from public.envax_list_payments(w);
 if before_n<>1 then raise exception 'DUPLICATE_PAYMENT'; end if;
 select unapplied_minor into n from public.envax_list_payments(w) where id=p;
 if n is distinct from 0 then raise exception 'UNAPPLIED_FAILED'; end if;
 perform pg_temp.test_invite_member(w,current_setting('test.cashier')::uuid,'cashier');
 perform public.envax_grant_account(w,a,current_setting('test.cashier')::uuid,true);
 perform public.envax_revoke_member(w,current_setting('test.cashier')::uuid);
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 if exists(select 1 from public.envax_list_workspaces() where id=w) then raise exception 'REVOKED_WORKSPACE_LEAK'; end if;
 if exists(select 1 from public.envax_list_accounts(w)) then raise exception 'REVOKED_ACCOUNT_LEAK'; end if;
 begin
  perform public.envax_apply_payment(w,p,gen_random_uuid(),payload);
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if; denied:=true;
 end;
 if not denied then raise exception 'REVOKED_WRITE'; end if;
end $$;
rollback;
