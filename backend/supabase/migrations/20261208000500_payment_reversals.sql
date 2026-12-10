-- ENVAX Pay migration 5: append-only reversals for recorded payments/allocations.
begin;

create table envax.payment_reversal (
 workspace_id uuid not null,
 id uuid not null default gen_random_uuid(),
 payment_id uuid not null,
 amount_minor bigint not null check(amount_minor>0),
 reason text not null check(length(trim(reason)) between 1 and 240),
 occurred_at timestamptz not null default now(),
 created_by uuid not null references auth.users(id),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,idempotency_key),
 foreign key(workspace_id,payment_id) references envax.payment(workspace_id,id)
);
create index payment_reversal_by_payment on envax.payment_reversal(workspace_id,payment_id);

create table envax.allocation_reversal (
 workspace_id uuid not null,
 payment_reversal_id uuid not null,
 payment_id uuid not null,
 obligation_id uuid not null,
 amount_minor bigint not null check(amount_minor>0),
 created_at timestamptz not null default now(),
 primary key(workspace_id,payment_reversal_id,payment_id,obligation_id),
 foreign key(workspace_id,payment_reversal_id) references envax.payment_reversal(workspace_id,id),
 foreign key(workspace_id,payment_id,obligation_id) references envax.allocation(workspace_id,payment_id,obligation_id)
);
create index allocation_reversal_by_allocation on envax.allocation_reversal(workspace_id,payment_id,obligation_id);

alter table envax.payment_reversal enable row level security;
alter table envax.allocation_reversal enable row level security;
create policy payment_reversal_read on envax.payment_reversal for select to authenticated
 using(exists(select 1 from envax.payment p where p.workspace_id=payment_reversal.workspace_id and p.id=payment_reversal.payment_id));
create policy allocation_reversal_read on envax.allocation_reversal for select to authenticated
 using(envax.can_read_operations(workspace_id) and exists(
  select 1 from envax.payment p where p.workspace_id=allocation_reversal.workspace_id and p.id=allocation_reversal.payment_id));
grant select(workspace_id,id,payment_id,amount_minor,reason,occurred_at,created_by,idempotency_key) on envax.payment_reversal to authenticated;
grant select on envax.allocation_reversal to authenticated;

create function envax.reject_financial_event_mutation() returns trigger
language plpgsql set search_path='' as $$
begin
 raise exception 'FINANCIAL_EVENT_IMMUTABLE';
end $$;
create trigger payment_reversal_immutable before update or delete on envax.payment_reversal
 for each row execute function envax.reject_financial_event_mutation();
create trigger allocation_reversal_immutable before update or delete on envax.allocation_reversal
 for each row execute function envax.reject_financial_event_mutation();
revoke execute on function envax.reject_financial_event_mutation() from public,anon,authenticated;

-- Preserve original allocation rows. This guard limits their cumulative face
-- amount to the payment principal not yet reversed, so released/reversed cash
-- cannot be allocated again through either payment RPC.
create function envax.guard_allocation_capacity() returns trigger
language plpgsql security definer set search_path='' as $$
declare v_payment_amount bigint; v_reversed numeric; v_existing_active numeric; v_row_reversed numeric:=0;
begin
 if tg_op='DELETE' then raise exception 'ALLOCATION_HISTORY_IMMUTABLE'; end if;
 if tg_op='UPDATE' and (new.workspace_id,new.payment_id,new.obligation_id) is distinct from
  (old.workspace_id,old.payment_id,old.obligation_id) then raise exception 'ALLOCATION_HISTORY_IMMUTABLE'; end if;
 select p.amount_minor into v_payment_amount from envax.payment p
 where p.workspace_id=new.workspace_id and p.id=new.payment_id;
 if not found then raise exception 'PAYMENT_NOT_FOUND'; end if;
 select coalesce(sum(r.amount_minor),0) into v_reversed from envax.payment_reversal r
 where r.workspace_id=new.workspace_id and r.payment_id=new.payment_id;
 select coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0) into v_existing_active
 from envax.allocation a
 left join lateral (select sum(x.amount_minor) reversed_minor from envax.allocation_reversal x
  where x.workspace_id=a.workspace_id and x.payment_id=a.payment_id and x.obligation_id=a.obligation_id) ar on true
 where a.workspace_id=new.workspace_id and a.payment_id=new.payment_id
  and (tg_op<>'UPDATE' or (a.obligation_id,a.payment_id)<>(old.obligation_id,old.payment_id));
 if tg_op='UPDATE' then
  select coalesce(sum(x.amount_minor),0) into v_row_reversed from envax.allocation_reversal x
  where x.workspace_id=old.workspace_id and x.payment_id=old.payment_id and x.obligation_id=old.obligation_id;
  if new.amount_minor<v_row_reversed then raise exception 'ALLOCATION_BELOW_REVERSED_AMOUNT'; end if;
 end if;
 if v_existing_active+new.amount_minor-v_row_reversed>v_payment_amount-v_reversed then
  raise exception 'PAYMENT_REVERSED_ALLOCATION_CAPACITY';
 end if;
 return new;
end $$;
create trigger allocation_capacity_guard before insert or update or delete on envax.allocation
 for each row execute function envax.guard_allocation_capacity();
revoke execute on function envax.guard_allocation_capacity() from public,anon,authenticated;

-- Stable balance outputs now reflect reversal events without rewriting either
-- the original payment or the original allocation rows.
create or replace function public.envax_obligation_balances(p_workspace uuid)
returns table(id uuid,direction text,currency text,amount_minor bigint,paid_minor numeric,balance_minor numeric,payment_status text,due_date date)
language plpgsql stable security definer set search_path='' as $$
begin
 if not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 return query
 select o.id,o.direction,o.currency,o.amount_minor,
  coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0),
  o.amount_minor-coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0),
  case when coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0)=o.amount_minor then 'paid'
   when coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0)>0 then 'partial' else 'pending' end,
  o.due_date
 from envax.obligation o
 left join envax.allocation a on a.workspace_id=o.workspace_id and a.obligation_id=o.id
 left join lateral (
  select sum(x.amount_minor) as reversed_minor from envax.allocation_reversal x
  where x.workspace_id=a.workspace_id and x.payment_id=a.payment_id and x.obligation_id=a.obligation_id
 ) ar on true
 where o.workspace_id=p_workspace group by o.workspace_id,o.id;
end $$;

-- Keep the existing signature and pagination semantics. Rights are checked
-- explicitly because the security-definer body reads private reversal events.
create or replace function public.envax_list_payments(p_workspace uuid,p_limit int default 50,p_before timestamptz default null,p_before_id uuid default null)
returns table(id uuid,account_id uuid,direction text,method text,amount_minor bigint,currency text,occurred_at timestamptz,unapplied_minor numeric)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or envax.role_in(p_workspace) is null then raise exception 'FORBIDDEN'; end if;
 return query
 select p.id,p.account_id,p.direction,p.method,p.amount_minor,p.currency,p.occurred_at,
  case when envax.can_read_operations(p_workspace) then
   p.amount_minor-coalesce(pr.reversed_minor,0)-coalesce(a.allocated_minor,0)+coalesce(ar.reversed_minor,0)
   else null::numeric end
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

create function public.envax_reverse_payment(
 p_workspace uuid,p_payment uuid,p_amount bigint,p_allocations jsonb,p_key uuid,p_reason text
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 v_payment envax.payment%rowtype; v_existing envax.payment_reversal%rowtype;
 v_payload jsonb; v_id uuid; v_item jsonb; v_obligation uuid; v_amount bigint;
 v_alloc envax.allocation%rowtype; v_payment_reversed numeric; v_allocation_reversed numeric;
 v_active_allocation numeric; v_unapplied numeric; v_requested_allocation_reversal numeric:=0;
 v_seen uuid[]:=array[]::uuid[];
begin
 if auth.uid() is null or p_workspace is null or p_payment is null or p_key is null
  or p_amount is null or p_amount<=0 or p_reason is null or length(trim(p_reason)) not between 1 and 240
  or jsonb_typeof(p_allocations) is distinct from 'array' then
  raise exception 'INVALID_REVERSAL';
 end if;
 if jsonb_array_length(p_allocations)>100 then raise exception 'INVALID_REVERSAL'; end if;
 if not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found then raise exception 'FORBIDDEN'; end if;
 select * into v_payment from envax.payment p where p.workspace_id=p_workspace and p.id=p_payment;
 if not found or not coalesce(envax.can_record_account(p_workspace,v_payment.account_id),false) then raise exception 'FORBIDDEN'; end if;

 v_payload:=jsonb_build_object('payment',p_payment,'amount_minor',p_amount,'allocations',p_allocations,'reason',trim(p_reason));
 select * into v_existing from envax.payment_reversal r
 where r.workspace_id=p_workspace and r.idempotency_key=p_key;
 if found then
  if v_existing.payment_id is distinct from p_payment or v_existing.request_payload is distinct from v_payload
   or v_existing.created_by is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return v_existing.id;
 end if;

 select coalesce(sum(r.amount_minor),0) into v_payment_reversed from envax.payment_reversal r
 where r.workspace_id=p_workspace and r.payment_id=p_payment;
 if v_payment_reversed+p_amount>v_payment.amount_minor then raise exception 'PAYMENT_OVER_REVERSAL'; end if;
 v_active_allocation:=coalesce((select sum(a.amount_minor) from envax.allocation a where a.workspace_id=p_workspace and a.payment_id=p_payment),0)
  -coalesce((select sum(ar.amount_minor) from envax.allocation_reversal ar where ar.workspace_id=p_workspace and ar.payment_id=p_payment),0);
 v_unapplied:=v_payment.amount_minor-v_payment_reversed-v_active_allocation;

 for v_item in select value from jsonb_array_elements(p_allocations) loop
  if jsonb_typeof(v_item) is distinct from 'object'
   or jsonb_typeof(v_item->'amount_minor') is distinct from 'number'
   or (v_item->>'amount_minor') !~ '^[0-9]+$' then raise exception 'INVALID_ALLOCATION_REVERSAL'; end if;
  v_obligation:=(v_item->>'obligation_id')::uuid; v_amount:=(v_item->>'amount_minor')::bigint;
  if v_obligation is null or v_amount is null or v_amount<=0 or v_obligation=any(v_seen) then
   raise exception 'INVALID_OR_DUPLICATE_ALLOCATION_REVERSAL'; end if;
  v_seen:=array_append(v_seen,v_obligation);
  select * into v_alloc from envax.allocation a
   where a.workspace_id=p_workspace and a.payment_id=p_payment and a.obligation_id=v_obligation;
  if not found then raise exception 'ALLOCATION_NOT_FOUND'; end if;
  select coalesce(sum(ar.amount_minor),0) into v_allocation_reversed from envax.allocation_reversal ar
   where ar.workspace_id=p_workspace and ar.payment_id=p_payment and ar.obligation_id=v_obligation;
  if v_allocation_reversed+v_amount>v_alloc.amount_minor then raise exception 'ALLOCATION_OVER_REVERSAL'; end if;
  v_requested_allocation_reversal:=v_requested_allocation_reversal+v_amount;
 end loop;
 if v_requested_allocation_reversal>v_active_allocation then raise exception 'ALLOCATION_OVER_REVERSAL'; end if;
 if v_requested_allocation_reversal<greatest(0,p_amount-v_unapplied) then
  raise exception 'REVERSAL_REQUIRES_ALLOCATION_REVERSAL';
 end if;

 insert into envax.payment_reversal(workspace_id,payment_id,amount_minor,reason,created_by,idempotency_key,request_payload)
 values(p_workspace,p_payment,p_amount,trim(p_reason),auth.uid(),p_key,v_payload) returning id into v_id;
 for v_item in select value from jsonb_array_elements(p_allocations) loop
  insert into envax.allocation_reversal(workspace_id,payment_reversal_id,payment_id,obligation_id,amount_minor)
  values(p_workspace,v_id,p_payment,(v_item->>'obligation_id')::uuid,(v_item->>'amount_minor')::bigint);
 end loop;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'payment.reversed',p_payment);
 return v_id;
end $$;

-- Replace the posting projection, preserving the existing columns and adding
-- equal-and-opposite entries for every reversal event.
create or replace view envax.account_posting with (security_invoker=true) as
 select p.workspace_id,p.id as movement_id,'payment'::text as movement_type,
  ('account:'||p.account_id::text) as ledger_account,p.account_id,p.currency,
  case when p.direction='in' then p.amount_minor else 0::bigint end as debit_minor,
  case when p.direction='out' then p.amount_minor else 0::bigint end as credit_minor,p.occurred_at
 from envax.payment p
 union all
 select p.workspace_id,p.id,'payment'::text,'payment_clearing',null::uuid,p.currency,
  case when p.direction='out' then p.amount_minor else 0::bigint end,
  case when p.direction='in' then p.amount_minor else 0::bigint end,p.occurred_at
 from envax.payment p
 union all
 select r.workspace_id,r.id,'payment_reversal'::text,('account:'||p.account_id::text),p.account_id,p.currency,
  case when p.direction='out' then r.amount_minor else 0::bigint end,
  case when p.direction='in' then r.amount_minor else 0::bigint end,r.occurred_at
 from envax.payment_reversal r join envax.payment p on p.workspace_id=r.workspace_id and p.id=r.payment_id
 union all
 select r.workspace_id,r.id,'payment_reversal'::text,'payment_clearing',null::uuid,p.currency,
  case when p.direction='in' then r.amount_minor else 0::bigint end,
  case when p.direction='out' then r.amount_minor else 0::bigint end,r.occurred_at
 from envax.payment_reversal r join envax.payment p on p.workspace_id=r.workspace_id and p.id=r.payment_id
 union all
 select t.workspace_id,t.id,'internal_transfer'::text,
  ('account:'||t.destination_account_id::text),t.destination_account_id,t.currency,t.amount_minor,0::bigint,t.occurred_at
 from envax.internal_transfer t
 union all
 select t.workspace_id,t.id,'internal_transfer'::text,
  ('account:'||t.source_account_id::text),t.source_account_id,t.currency,0::bigint,t.amount_minor,t.occurred_at
 from envax.internal_transfer t;

revoke execute on function envax.guard_allocation_capacity() from public,anon,authenticated;
revoke execute on function public.envax_reverse_payment(uuid,uuid,bigint,jsonb,uuid,text) from public,anon,authenticated;
grant execute on function public.envax_reverse_payment(uuid,uuid,bigint,jsonb,uuid,text) to authenticated;
commit;
