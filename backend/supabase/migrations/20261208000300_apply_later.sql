-- ENVAX Pay: apply previously recorded payments and expose authenticated read RPCs.
begin;
create table envax.allocation_request (
 workspace_id uuid not null, request_key uuid not null, payment_id uuid not null,
 actor_id uuid not null references auth.users(id), payload jsonb not null,
 created_at timestamptz not null default now(), primary key(workspace_id,request_key),
 foreign key(workspace_id,payment_id) references envax.payment(workspace_id,id)
);
alter table envax.allocation_request enable row level security;
-- No client grants or policies: only the RPC may access retry records.
create function public.envax_apply_payment(p_workspace uuid,p_payment uuid,p_key uuid,p_allocations jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare v_payment envax.payment%rowtype; v_request envax.allocation_request%rowtype;
 v_ob envax.obligation%rowtype; v_item jsonb; v_oid uuid; v_amount bigint;
 v_used numeric; v_total numeric; v_seen uuid[]:=array[]::uuid[];
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 if p_key is null or jsonb_typeof(p_allocations) is distinct from 'array' then raise exception 'INVALID_ALLOCATIONS'; end if;
 if jsonb_array_length(p_allocations) not between 1 and 100 then raise exception 'INVALID_ALLOCATIONS'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 select * into v_payment from envax.payment where workspace_id=p_workspace and id=p_payment;
 if not found or not coalesce(envax.can_record_account(p_workspace,v_payment.account_id),false) then raise exception 'FORBIDDEN'; end if;
 select * into v_request from envax.allocation_request where workspace_id=p_workspace and request_key=p_key;
 if found then
  if v_request.payment_id is distinct from p_payment or v_request.actor_id is distinct from auth.uid() or v_request.payload is distinct from p_allocations then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return p_payment;
 end if;
 select coalesce(sum(amount_minor),0) into v_total from envax.allocation where workspace_id=p_workspace and payment_id=p_payment;
 for v_item in select value from jsonb_array_elements(p_allocations) loop
  if jsonb_typeof(v_item) is distinct from 'object' or jsonb_typeof(v_item->'amount_minor') is distinct from 'number' or (v_item->>'amount_minor') !~ '^[0-9]+$' then raise exception 'INVALID_ALLOCATION'; end if;
  v_oid:=(v_item->>'obligation_id')::uuid; v_amount:=(v_item->>'amount_minor')::bigint;
  if v_oid is null or v_amount is null or v_amount<=0 or v_oid=any(v_seen) then raise exception 'INVALID_OR_DUPLICATE_ALLOCATION'; end if;
  v_seen:=array_append(v_seen,v_oid);
  select * into v_ob from envax.obligation where workspace_id=p_workspace and id=v_oid;
  if not found or v_ob.currency is distinct from v_payment.currency or v_ob.direction is distinct from (case when v_payment.direction='in' then 'receivable' else 'payable' end) then raise exception 'OBLIGATION_MISMATCH'; end if;
  select coalesce(sum(amount_minor),0) into v_used from envax.allocation where workspace_id=p_workspace and obligation_id=v_oid;
  if v_used+v_amount>v_ob.amount_minor then raise exception 'OBLIGATION_OVERPAYMENT'; end if;
  v_total:=v_total+v_amount;
  if v_total>v_payment.amount_minor then raise exception 'PAYMENT_OVERALLOCATION'; end if;
  insert into envax.allocation(workspace_id,payment_id,obligation_id,amount_minor) values(p_workspace,p_payment,v_oid,v_amount)
  on conflict(workspace_id,payment_id,obligation_id) do update set amount_minor=envax.allocation.amount_minor+excluded.amount_minor;
 end loop;
 insert into envax.allocation_request(workspace_id,request_key,payment_id,actor_id,payload) values(p_workspace,p_key,p_payment,auth.uid(),p_allocations);
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'payment.applied',p_payment);
 return p_payment;
end $$;
create function public.envax_list_workspaces() returns table(id uuid,name text,kind text,role text)
language sql stable security invoker set search_path='' as $$
 select w.id,w.name,w.kind,envax.role_in(w.id) from envax.workspace w order by w.name,w.id
$$;
create function public.envax_list_accounts(p_workspace uuid) returns table(id uuid,label text,kind text,currency text,active boolean,can_record boolean)
language sql stable security invoker set search_path='' as $$
 select a.id,a.label,a.kind,a.currency,a.active,coalesce(envax.can_record_account(a.workspace_id,a.id),false)
 from envax.account a where a.workspace_id=p_workspace order by a.label,a.id
$$;
create function public.envax_list_payments(p_workspace uuid,p_limit int default 50,p_before timestamptz default null,p_before_id uuid default null)
returns table(id uuid,account_id uuid,direction text,method text,amount_minor bigint,currency text,occurred_at timestamptz,unapplied_minor numeric)
language sql stable security invoker set search_path='' as $$
 select p.id,p.account_id,p.direction,p.method,p.amount_minor,p.currency,p.occurred_at,
 case when envax.can_read_operations(p_workspace) then p.amount_minor-coalesce((select sum(a.amount_minor) from envax.allocation a where a.workspace_id=p.workspace_id and a.payment_id=p.id),0) else null end
 from envax.payment p where p.workspace_id=p_workspace
 and ((p_before is null and p_before_id is null) or (p_before is not null and p_before_id is not null and (p.occurred_at,p.id)<(p_before,p_before_id)))
 order by p.occurred_at desc,p.id desc limit least(100,greatest(1,coalesce(p_limit,50)))
$$;
create function public.envax_revoke_account(p_workspace uuid,p_account uuid,p_user uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 if envax.role_in(p_workspace) is distinct from 'owner' then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 delete from envax.account_access where workspace_id=p_workspace and account_id=p_account and user_id=p_user;
 if found then insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'account.access_revoked',p_account); end if;
end $$;
create function public.envax_revoke_member(p_workspace uuid,p_user uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 if envax.role_in(p_workspace) is distinct from 'owner' then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 update envax.member set active=false where workspace_id=p_workspace and user_id=p_user and role<>'owner' and active;
 if found then
  delete from envax.account_access where workspace_id=p_workspace and user_id=p_user;
  insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'member.revoked',p_user);
 end if;
end $$;
revoke execute on function public.envax_apply_payment(uuid,uuid,uuid,jsonb),public.envax_list_workspaces(),public.envax_list_accounts(uuid),public.envax_list_payments(uuid,int,timestamptz,uuid),public.envax_revoke_account(uuid,uuid,uuid),public.envax_revoke_member(uuid,uuid) from public,anon,authenticated;
grant execute on function public.envax_apply_payment(uuid,uuid,uuid,jsonb),public.envax_list_workspaces(),public.envax_list_accounts(uuid),public.envax_list_payments(uuid,int,timestamptz,uuid),public.envax_revoke_account(uuid,uuid,uuid),public.envax_revoke_member(uuid,uuid) to authenticated;
commit;
