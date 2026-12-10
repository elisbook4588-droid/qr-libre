-- ENVAX Pay migration 10: workspace-scoped, auditable operation categories.
begin;

create table envax.category (
 workspace_id uuid not null references envax.workspace(id),
 id uuid not null default gen_random_uuid(),
 name text not null check(length(trim(name)) between 1 and 120),
 direction text not null check(direction in ('income','expense','both')),
 active boolean not null default true,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default clock_timestamp(),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,idempotency_key)
);
create index category_by_name on envax.category(workspace_id,lower(name),id);
alter table envax.category enable row level security;
create policy category_read on envax.category for select to authenticated
 using(envax.can_read_operations(workspace_id));
revoke all on envax.category from public,anon,authenticated;
grant select(workspace_id,id,name,direction,active,created_at) on envax.category to authenticated;

alter table envax.operation add column category_id uuid;
alter table envax.operation add constraint operation_category_tenant_fk
 foreign key(workspace_id,category_id) references envax.category(workspace_id,id);
alter table envax.payment add column category_id uuid;
alter table envax.payment add constraint payment_category_tenant_fk
 foreign key(workspace_id,category_id) references envax.category(workspace_id,id);

-- Retry payloads stay private and category_id remains nullable for historic rows.
revoke all on envax.operation from authenticated,anon,public;
grant select(workspace_id,id,kind,condition,external_ref,counterparty_id,created_by,created_at,
 amount_minor,currency,direction,status,idempotency_key,category_id) on envax.operation to authenticated;
revoke all on envax.payment from authenticated,anon,public;
grant select(workspace_id,id,account_id,direction,method,amount_minor,currency,occurred_at,created_at,
 created_by,idempotency_key,category_id) on envax.payment to authenticated;

create function envax.require_active_operation_category()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_category_direction text;
begin
 if new.category_id is null then return new; end if;
 select c.direction into v_category_direction from envax.category c
 where c.workspace_id=new.workspace_id and c.id=new.category_id and c.active;
 if not found then
  if exists(select 1 from envax.category c where c.workspace_id=new.workspace_id and c.id=new.category_id) then
   raise exception 'CATEGORY_INACTIVE';
  end if;
  -- The composite foreign key reports a missing/cross-tenant category.
  return new;
 end if;
 if v_category_direction<>'both' and
  v_category_direction is distinct from (case new.direction when 'in' then 'income' when 'out' then 'expense' end) then
  raise exception 'CATEGORY_DIRECTION_MISMATCH';
 end if;
 return new;
end $$;
create trigger operation_requires_active_category
 before insert or update of workspace_id,direction,category_id on envax.operation
 for each row execute function envax.require_active_operation_category();

create function envax.require_active_payment_category()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_category_direction text;
begin
 if new.category_id is null then return new; end if;
 select c.direction into v_category_direction from envax.category c
 where c.workspace_id=new.workspace_id and c.id=new.category_id and c.active;
 if not found then
  if exists(select 1 from envax.category c where c.workspace_id=new.workspace_id and c.id=new.category_id) then
   raise exception 'CATEGORY_INACTIVE';
  end if;
  return new;
 end if;
 if v_category_direction<>'both' and
  v_category_direction is distinct from (case new.direction when 'in' then 'income' when 'out' then 'expense' end) then
  raise exception 'CATEGORY_DIRECTION_MISMATCH';
 end if;
 return new;
end $$;
create trigger payment_requires_active_category
 before insert or update of workspace_id,direction,category_id on envax.payment
 for each row execute function envax.require_active_payment_category();

create function public.envax_list_categories(p_workspace uuid)
returns table(category_id uuid,name text,direction text,active boolean,created_at timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or p_workspace is null or not envax.can_read_operations(p_workspace) then
  raise exception 'FORBIDDEN';
 end if;
 return query select c.id,c.name,c.direction,c.active,c.created_at
 from envax.category c where c.workspace_id=p_workspace order by lower(c.name),c.id;
end $$;

create function public.envax_create_category(p_workspace uuid,p_name text,p_direction text,p_key uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_existing envax.category%rowtype; v_payload jsonb; v_name text;
begin
 if auth.uid() is null or p_workspace is null or p_name is null or p_direction is null or p_key is null then
  raise exception 'INVALID_CATEGORY';
 end if;
 v_name:=trim(p_name);
 if length(v_name) not between 1 and 120 then raise exception 'INVALID_CATEGORY'; end if;
 if p_direction not in ('income','expense','both') then raise exception 'INVALID_CATEGORY_DIRECTION'; end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then raise exception 'FORBIDDEN'; end if;
 v_payload:=jsonb_build_object('name',v_name,'direction',p_direction);
 select * into v_existing from envax.category c where c.workspace_id=p_workspace and c.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload or v_existing.created_by is distinct from auth.uid() then
   raise exception 'IDEMPOTENCY_CONFLICT';
  end if;
  return v_existing.id;
 end if;
 insert into envax.category(workspace_id,name,direction,created_by,idempotency_key,request_payload)
 values(p_workspace,v_name,p_direction,auth.uid(),p_key,v_payload) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'category.created',v_id);
 return v_id;
end $$;

create function public.envax_deactivate_category(p_workspace uuid,p_category uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_changed integer;
begin
 if auth.uid() is null or p_workspace is null or p_category is null
  or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 update envax.category c set active=false
 where c.workspace_id=p_workspace and c.id=p_category and c.active;
 get diagnostics v_changed=row_count;
 if v_changed=0 and not exists(select 1 from envax.category c where c.workspace_id=p_workspace and c.id=p_category) then
  raise exception 'CATEGORY_NOT_FOUND';
 end if;
 if v_changed=1 then
  insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
  values(p_workspace,auth.uid(),'category.deactivated',p_category);
 end if;
end $$;

-- Recreate RPCs with a trailing nullable category parameter. Keeping the
-- payload's original JSON byte-shape when NULL preserves all legacy retries.
revoke execute on function public.envax_record_operation(uuid,text,bigint,text,text,text,text,uuid,text,uuid) from public,anon,authenticated;
drop function public.envax_record_operation(uuid,text,bigint,text,text,text,text,uuid,text,uuid);
create function public.envax_record_operation(
 p_workspace uuid,p_kind text,p_amount bigint,p_currency text,p_direction text,
 p_condition text,p_reference text,p_counterparty uuid,p_status text,p_key uuid,p_category uuid default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_existing envax.operation%rowtype; v_payload jsonb; v_category_direction text;
begin
 if auth.uid() is null or p_workspace is null or p_kind is null or p_amount is null or p_amount<=0
  or p_currency is null or p_currency !~ '^[A-Z]{3}$' or p_direction is null or p_direction not in ('in','out')
  or p_condition is null or p_condition not in ('cash','credit','prepaid') or p_status is null
  or p_status not in ('open','completed','cancelled') or p_key is null
  or (p_reference is not null and length(trim(p_reference))>120) then raise exception 'INVALID_OPERATION'; end if;
 if p_kind not in ('sale','purchase','expense','service','refund','loan','other','order') then raise exception 'INVALID_OPERATION_KIND'; end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then raise exception 'FORBIDDEN'; end if;
 if p_category is not null then
  select c.direction into v_category_direction from envax.category c
  where c.workspace_id=p_workspace and c.id=p_category and c.active;
  if not found then
   if exists(select 1 from envax.category c where c.workspace_id=p_workspace and c.id=p_category) then raise exception 'CATEGORY_INACTIVE'; end if;
   raise exception foreign_key_violation using message='CATEGORY_NOT_FOUND';
  end if;
  if v_category_direction<>'both' and v_category_direction is distinct from (case p_direction when 'in' then 'income' else 'expense' end) then
   raise exception 'CATEGORY_DIRECTION_MISMATCH';
  end if;
 end if;
 v_payload:=jsonb_build_object('kind',p_kind,'amount_minor',p_amount,'currency',p_currency,'direction',p_direction,
  'condition',p_condition,'reference',nullif(trim(p_reference),''),'counterparty',p_counterparty,'status',p_status);
 if p_category is not null then v_payload:=v_payload||jsonb_build_object('category_id',p_category); end if;
 select * into v_existing from envax.operation o where o.workspace_id=p_workspace and o.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload or v_existing.created_by is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return v_existing.id;
 end if;
 insert into envax.operation(workspace_id,kind,condition,external_ref,counterparty_id,created_by,
  amount_minor,currency,direction,status,idempotency_key,request_payload,category_id)
 values(p_workspace,p_kind,p_condition,nullif(trim(p_reference),''),p_counterparty,auth.uid(),p_amount,p_currency,
  p_direction,p_status,p_key,v_payload,p_category) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'operation.recorded',v_id);
 return v_id;
end $$;

revoke execute on function public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text,uuid) from public,anon,authenticated;
drop function public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text,uuid);
create function public.envax_create_obligation(
 p_workspace uuid,p_kind text,p_condition text,p_direction text,p_amount bigint,p_currency text,
 p_due date,p_reference text,p_key uuid,p_category uuid default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_operation_id uuid; v_obligation_id uuid; v_existing envax.operation%rowtype; v_payload jsonb;
 v_reference text; v_category_direction text; v_operation_direction text;
begin
 if auth.uid() is null or p_workspace is null or p_kind is null or p_kind not in ('sale','purchase','expense','service','refund','loan','other')
  or p_condition is null or p_condition not in ('cash','credit','prepaid') or p_direction is null or p_direction not in ('receivable','payable')
  or p_amount is null or p_amount<=0 or p_currency is null or p_currency !~ '^[A-Z]{3}$' or p_key is null
  or (p_reference is not null and length(trim(p_reference))>120) then raise exception 'INVALID_OBLIGATION'; end if;
 if (p_kind='sale' and p_direction is distinct from 'receivable') or (p_kind in ('purchase','expense') and p_direction is distinct from 'payable') then
  raise exception 'DIRECTION_MISMATCH'; end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then raise exception 'FORBIDDEN'; end if;
 if p_category is not null then
  select c.direction into v_category_direction from envax.category c
  where c.workspace_id=p_workspace and c.id=p_category and c.active;
  if not found then
   if exists(select 1 from envax.category c where c.workspace_id=p_workspace and c.id=p_category) then raise exception 'CATEGORY_INACTIVE'; end if;
   raise exception foreign_key_violation using message='CATEGORY_NOT_FOUND';
  end if;
  if v_category_direction<>'both' and v_category_direction is distinct from (case p_direction when 'receivable' then 'income' else 'expense' end) then
   raise exception 'CATEGORY_DIRECTION_MISMATCH';
  end if;
 end if;
 v_reference:=nullif(trim(p_reference),''); v_operation_direction:=case when p_direction='receivable' then 'in' else 'out' end;
 v_payload:=jsonb_build_object('kind',p_kind,'condition',p_condition,'direction',p_direction,
  'amount_minor',p_amount,'currency',p_currency,'due_date',p_due,'reference',v_reference);
 if p_category is not null then v_payload:=v_payload||jsonb_build_object('category_id',p_category); end if;
 select * into v_existing from envax.operation o where o.workspace_id=p_workspace and o.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload or v_existing.created_by is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  select ob.id into v_obligation_id from envax.obligation ob where ob.workspace_id=p_workspace and ob.operation_id=v_existing.id;
  if not found then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return v_obligation_id;
 end if;
 insert into envax.operation(workspace_id,kind,condition,external_ref,created_by,amount_minor,currency,
  direction,status,idempotency_key,request_payload,category_id)
 values(p_workspace,p_kind,p_condition,v_reference,auth.uid(),p_amount,p_currency,v_operation_direction,
  'open',p_key,v_payload,p_category) returning id into v_operation_id;
 insert into envax.obligation(workspace_id,operation_id,direction,amount_minor,currency,due_date)
 values(p_workspace,v_operation_id,p_direction,p_amount,p_currency,p_due) returning id into v_obligation_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'obligation.created',v_obligation_id);
 return v_obligation_id;
end $$;

revoke execute on function public.envax_record_payment(uuid,uuid,text,text,bigint,text,timestamptz,uuid,jsonb) from public,anon,authenticated;
drop function public.envax_record_payment(uuid,uuid,text,text,bigint,text,timestamptz,uuid,jsonb);
create function public.envax_record_payment(
 p_workspace uuid,p_account uuid,p_direction text,p_method text,p_amount bigint,p_currency text,
 p_occurred timestamptz,p_key uuid,p_allocations jsonb default '[]'::jsonb,p_category uuid default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_payload jsonb; v_existing jsonb; v_actor uuid; v_currency text; v_kind text;
 v_item jsonb; v_oid uuid; v_amount bigint; v_total numeric:=0; v_allocated numeric; v_ob envax.obligation%rowtype;
 v_seen uuid[]:=array[]::uuid[]; v_category_direction text;
begin
 if auth.uid() is null or not coalesce(envax.can_record_account(p_workspace,p_account),false) then raise exception 'FORBIDDEN'; end if;
 if p_key is null or p_occurred is null or p_amount is null or p_amount<=0 or p_direction is null or p_direction not in ('in','out')
  or p_method is null or p_method not in ('cash','transfer','card','cheque','other') or p_currency is null then raise exception 'INVALID_PAYMENT'; end if;
 if jsonb_typeof(p_allocations) is distinct from 'array' or jsonb_array_length(p_allocations)>100 then raise exception 'INVALID_ALLOCATIONS'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 if not coalesce(envax.can_record_account(p_workspace,p_account),false) then raise exception 'FORBIDDEN'; end if;
 select currency,kind into v_currency,v_kind from envax.account where workspace_id=p_workspace and id=p_account and active;
 if not found or v_currency is distinct from p_currency then raise exception 'ACCOUNT_OR_CURRENCY_MISMATCH'; end if;
 if (p_method='cash') is distinct from (v_kind='cash') then raise exception 'METHOD_ACCOUNT_MISMATCH'; end if;
 if p_category is not null then
  select c.direction into v_category_direction from envax.category c
  where c.workspace_id=p_workspace and c.id=p_category and c.active;
  if not found then
   if exists(select 1 from envax.category c where c.workspace_id=p_workspace and c.id=p_category) then raise exception 'CATEGORY_INACTIVE'; end if;
   raise exception foreign_key_violation using message='CATEGORY_NOT_FOUND';
  end if;
  if v_category_direction<>'both' and v_category_direction is distinct from (case p_direction when 'in' then 'income' else 'expense' end) then
   raise exception 'CATEGORY_DIRECTION_MISMATCH';
  end if;
 end if;
 v_payload:=jsonb_build_object('account',p_account,'direction',p_direction,'method',p_method,'amount',p_amount,
  'currency',p_currency,'occurred',extract(epoch from p_occurred),'allocations',p_allocations);
 if p_category is not null then v_payload:=v_payload||jsonb_build_object('category_id',p_category); end if;
 select id,request_payload,created_by into v_id,v_existing,v_actor from envax.payment where workspace_id=p_workspace and idempotency_key=p_key;
 if found then
  if v_existing is distinct from v_payload or v_actor is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return v_id;
 end if;
 for v_item in select value from jsonb_array_elements(p_allocations) loop
  if jsonb_typeof(v_item) is distinct from 'object' or jsonb_typeof(v_item->'amount_minor') is distinct from 'number' or (v_item->>'amount_minor') !~ '^[0-9]+$' then raise exception 'INVALID_ALLOCATION'; end if;
  v_oid:=(v_item->>'obligation_id')::uuid; v_amount:=(v_item->>'amount_minor')::bigint;
  if v_oid is null or v_amount is null or v_amount<=0 or v_oid=any(v_seen) then raise exception 'INVALID_OR_DUPLICATE_ALLOCATION'; end if;
  v_seen:=array_append(v_seen,v_oid);
  select * into v_ob from envax.obligation where workspace_id=p_workspace and id=v_oid;
  if not found or v_ob.currency is distinct from p_currency or v_ob.direction is distinct from (case when p_direction='in' then 'receivable' else 'payable' end) then raise exception 'OBLIGATION_MISMATCH'; end if;
  select coalesce(sum(amount_minor),0) into v_allocated from envax.allocation where workspace_id=p_workspace and obligation_id=v_oid;
  if v_allocated+v_amount>v_ob.amount_minor then raise exception 'OBLIGATION_OVERPAYMENT'; end if;
  v_total:=v_total+v_amount; if v_total>p_amount then raise exception 'PAYMENT_OVERALLOCATION'; end if;
 end loop;
 insert into envax.payment(workspace_id,account_id,direction,method,amount_minor,currency,occurred_at,created_by,
  idempotency_key,request_payload,category_id)
 values(p_workspace,p_account,p_direction,p_method,p_amount,p_currency,p_occurred,auth.uid(),p_key,v_payload,p_category) returning id into v_id;
 for v_item in select value from jsonb_array_elements(p_allocations) loop
  insert into envax.allocation(workspace_id,payment_id,obligation_id,amount_minor)
  values(p_workspace,v_id,(v_item->>'obligation_id')::uuid,(v_item->>'amount_minor')::bigint);
 end loop;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'payment.manual_recorded',v_id);
 return v_id;
end $$;

-- Function return type changes require drop/recreate; category is inherited from
-- the operation linked to the obligation and history is retained on deactivation.
drop function public.envax_obligation_balances(uuid);
create function public.envax_obligation_balances(p_workspace uuid)
returns table(id uuid,direction text,currency text,amount_minor bigint,paid_minor numeric,balance_minor numeric,
 payment_status text,due_date date,category_id uuid)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 return query
 select o.id,o.direction,o.currency,o.amount_minor,
  coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0),
  o.amount_minor-coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0),
  case when coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0)=o.amount_minor then 'paid'
   when coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0)>0 then 'partial' else 'pending' end,
  o.due_date,op.category_id
 from envax.obligation o join envax.operation op on op.workspace_id=o.workspace_id and op.id=o.operation_id
 left join envax.allocation a on a.workspace_id=o.workspace_id and a.obligation_id=o.id
 left join lateral (
  select sum(x.amount_minor) as reversed_minor from envax.allocation_reversal x
  where x.workspace_id=a.workspace_id and x.payment_id=a.payment_id and x.obligation_id=a.obligation_id
 ) ar on true
 where o.workspace_id=p_workspace group by o.workspace_id,o.id,op.category_id;
end $$;

-- Recreate list RPCs to expose only the category identifier, never retry payloads.
drop function public.envax_list_operations(uuid,integer,timestamptz,uuid);
create function public.envax_list_operations(
 p_workspace uuid,p_limit integer default 50,p_before timestamptz default null,p_before_id uuid default null
) returns table(id uuid,kind text,amount_minor bigint,currency text,direction text,condition text,
 external_ref text,counterparty_id uuid,status text,created_by uuid,created_at timestamptz,category_id uuid)
language plpgsql stable security invoker set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 if (p_before is null) is distinct from (p_before_id is null) then raise exception 'INVALID_CURSOR'; end if;
 return query select o.id,o.kind,o.amount_minor,o.currency,o.direction,o.condition,o.external_ref,
  o.counterparty_id,o.status,o.created_by,o.created_at,o.category_id
 from envax.operation o where o.workspace_id=p_workspace
 and ((p_before is null and p_before_id is null) or (o.created_at,o.id)<(p_before,p_before_id))
 order by o.created_at desc,o.id desc limit least(200,greatest(1,coalesce(p_limit,50)));
end $$;

drop function public.envax_list_payments(uuid,integer,timestamptz,uuid);
create function public.envax_list_payments(p_workspace uuid,p_limit int default 50,
 p_before timestamptz default null,p_before_id uuid default null)
returns table(id uuid,account_id uuid,direction text,method text,amount_minor bigint,currency text,
 occurred_at timestamptz,unapplied_minor numeric,category_id uuid)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or envax.role_in(p_workspace) is null then raise exception 'FORBIDDEN'; end if;
 return query
 select p.id,p.account_id,p.direction,p.method,p.amount_minor,p.currency,p.occurred_at,
  case when envax.can_read_operations(p_workspace) then
   p.amount_minor-coalesce(pr.reversed_minor,0)-coalesce(a.allocated_minor,0)+coalesce(ar.reversed_minor,0)
   else null::numeric end,
  p.category_id
 from envax.payment p
 left join lateral (select sum(r.amount_minor) reversed_minor from envax.payment_reversal r
  where r.workspace_id=p.workspace_id and r.payment_id=p.id) pr on true
 left join lateral (select sum(x.amount_minor) allocated_minor from envax.allocation x
  where x.workspace_id=p.workspace_id and x.payment_id=p.id) a on true
 left join lateral (select sum(x.amount_minor) reversed_minor from envax.allocation_reversal x
  where x.workspace_id=p.workspace_id and x.payment_id=p.id) ar on true
 where p.workspace_id=p_workspace and envax.can_read_account(p_workspace,p.account_id)
  and ((p_before is null and p_before_id is null) or
   (p_before is not null and p_before_id is not null and (p.occurred_at,p.id)<(p_before,p_before_id)))
 order by p.occurred_at desc,p.id desc limit least(100,greatest(1,coalesce(p_limit,50)));
end $$;

revoke execute on function public.envax_list_categories(uuid),public.envax_create_category(uuid,text,text,uuid),
 public.envax_deactivate_category(uuid,uuid),
 public.envax_record_operation(uuid,text,bigint,text,text,text,text,uuid,text,uuid,uuid),
 public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text,uuid,uuid),
 public.envax_record_payment(uuid,uuid,text,text,bigint,text,timestamptz,uuid,jsonb,uuid),
 public.envax_obligation_balances(uuid),public.envax_list_operations(uuid,integer,timestamptz,uuid),
 public.envax_list_payments(uuid,integer,timestamptz,uuid) from public,anon,authenticated;
grant execute on function public.envax_list_categories(uuid),public.envax_create_category(uuid,text,text,uuid),
 public.envax_deactivate_category(uuid,uuid),
 public.envax_record_operation(uuid,text,bigint,text,text,text,text,uuid,text,uuid,uuid),
 public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text,uuid,uuid),
 public.envax_record_payment(uuid,uuid,text,text,bigint,text,timestamptz,uuid,jsonb,uuid),
 public.envax_obligation_balances(uuid),public.envax_list_operations(uuid,integer,timestamptz,uuid),
 public.envax_list_payments(uuid,integer,timestamptz,uuid) to authenticated;

commit;
