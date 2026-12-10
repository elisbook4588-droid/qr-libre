-- Disposable local PostgreSQL/Supabase database only; never use production data.
-- psql -v ON_ERROR_STOP=1 -v owner_id=<uuid> -v cashier_id=<uuid> -v outsider_id=<uuid> -f backend/tests/operation_registry_smoke.sql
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
declare
 w uuid; other_w uuid; operation_id uuid; retry_id uuid; order_id uuid; cashier_operation uuid;
 legacy_obligation uuid; legacy_retry uuid; legacy_operation uuid;
 key uuid:=gen_random_uuid(); obligation_key uuid:=gen_random_uuid(); blocked boolean:=false;
begin
 if to_regprocedure('public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text)') is not null then
  raise exception 'NON_IDEMPOTENT_OBLIGATION_RPC_STILL_EXISTS';
 end if;
 w:=public.envax_create_workspace('Operation registry test','business');
 other_w:=public.envax_create_workspace('Private operation test','personal');
 perform pg_temp.test_invite_member(w,current_setting('test.cashier')::uuid,'cashier');

 operation_id:=public.envax_record_operation(
  w,'sale',250000,'COP','in','cash','POS-001',null,'completed',key
 );
 retry_id:=public.envax_record_operation(
  w,'sale',250000,'COP','in','cash','POS-001',null,'completed',key
 );
 if operation_id<>retry_id then raise exception 'IDEMPOTENCY_DUPLICATED_OPERATION'; end if;
 blocked:=false;
 begin
  perform public.envax_record_operation(w,'sale',251000,'COP','in','cash','POS-001',null,'completed',key);
 exception when raise_exception then
  if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if;
  blocked:=true;
 end;
 if not blocked then raise exception 'IDEMPOTENCY_CONFLICT_NOT_BLOCKED'; end if;

 -- An order is an operation only: it must not manufacture an obligation.
 order_id:=public.envax_record_operation(
  w,'order',700000,'COP','in','credit','ORDER-42',null,'open',gen_random_uuid()
 );
 if not exists(select 1 from envax.operation where workspace_id=w and id=order_id and kind='order') then
  raise exception 'ORDER_NOT_REGISTERED';
 end if;
 if exists(select 1 from envax.obligation o where o.workspace_id=w and o.operation_id=order_id) then
  raise exception 'ORDER_CREATED_OBLIGATION';
 end if;
 if not exists(select 1 from public.envax_list_operations(w,50,null,null) where id=order_id and amount_minor=700000 and currency='COP' and direction='in' and condition='credit' and external_ref='ORDER-42' and status='open') then
  raise exception 'ORDER_LIST_FIELDS_MISSING';
 end if;
 if (select count(*) from envax.audit_event where workspace_id=w and action='operation.recorded' and entity_id in (operation_id,order_id))<>2 then
  raise exception 'OPERATION_AUDIT_MISSING_OR_DUPLICATED';
 end if;
 legacy_obligation:=public.envax_create_obligation(w,'sale','credit','receivable',5000,'COP',current_date+7,'IDEM-OBL-1',obligation_key);
 legacy_retry:=public.envax_create_obligation(w,'sale','credit','receivable',5000,'COP',current_date+7,'IDEM-OBL-1',obligation_key);
 if legacy_retry<>legacy_obligation then raise exception 'OBLIGATION_IDEMPOTENT_RETRY_FAILED'; end if;
 blocked:=false;
 begin
  perform public.envax_create_obligation(w,'sale','credit','receivable',5001,'COP',current_date+7,'IDEM-OBL-1',obligation_key);
 exception when raise_exception then
  if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if;
  blocked:=true;
 end;
 if not blocked then raise exception 'OBLIGATION_IDEMPOTENCY_CONFLICT_NOT_BLOCKED'; end if;
 select o.operation_id into legacy_operation from envax.obligation o where o.workspace_id=w and o.id=legacy_obligation;
 if (select count(*) from envax.operation where workspace_id=w and id=legacy_operation)<>1 then
  raise exception 'CREATE_OBLIGATION_OPERATION_DUPLICATED';
 end if;
 if not exists(select 1 from envax.operation where workspace_id=w and id=legacy_operation
  and amount_minor=5000 and currency='COP' and direction='in' and status='open'
  and idempotency_key=obligation_key) then
  raise exception 'OBLIGATION_OPERATION_FIELDS_MISSING';
 end if;
 if (select count(*) from envax.audit_event where workspace_id=w and action='obligation.created' and entity_id=legacy_obligation)<>1 then
  raise exception 'OBLIGATION_RETRY_DUPLICATED_AUDIT';
 end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 if not exists(select 1 from public.envax_list_operations(w,50,null,null) where id=operation_id) then
  raise exception 'AUTHORIZED_OPERATION_NOT_VISIBLE';
 end if;
 cashier_operation:=public.envax_record_operation(w,'expense',1000,'COP','out','cash',null,null,'open',gen_random_uuid());
 if cashier_operation is null then raise exception 'AUTHORIZED_CASHIER_OPERATION_FAILED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 blocked:=false;
 begin
  perform 1 from public.envax_list_operations(w,50,null,null);
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  blocked:=true;
 end;
 if not blocked then raise exception 'OUTSIDER_OPERATION_READ_ALLOWED'; end if;
 blocked:=false;
 begin
  perform public.envax_record_operation(w,'sale',1,'COP','in','cash',null,null,'open',gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  blocked:=true;
 end;
 if not blocked then raise exception 'OUTSIDER_OPERATION_WRITE_ALLOWED'; end if;
end $$;
rollback;
