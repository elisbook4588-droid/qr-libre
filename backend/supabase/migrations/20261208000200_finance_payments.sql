-- ENVAX Pay migration 2: manual recorded payments and atomic allocations.
begin;
create table envax.payment (
 workspace_id uuid not null, id uuid not null default gen_random_uuid(), account_id uuid not null,
 direction text not null check(direction in ('in','out')),
 method text not null check(method in ('cash','transfer','card','cheque','other')),
 amount_minor bigint not null check(amount_minor>0), currency text not null check(currency ~ '^[A-Z]{3}$'),
 occurred_at timestamptz not null, created_at timestamptz not null default now(),
 created_by uuid not null references auth.users(id), idempotency_key uuid not null,
 request_payload jsonb not null, primary key(workspace_id,id),
 unique(workspace_id,idempotency_key),
 foreign key(workspace_id,account_id) references envax.account(workspace_id,id)
);
create table envax.allocation (
 workspace_id uuid not null, payment_id uuid not null, obligation_id uuid not null,
 amount_minor bigint not null check(amount_minor>0),
 primary key(workspace_id,payment_id,obligation_id),
 foreign key(workspace_id,payment_id) references envax.payment(workspace_id,id),
 foreign key(workspace_id,obligation_id) references envax.obligation(workspace_id,id)
);
create index allocation_by_obligation on envax.allocation(workspace_id,obligation_id);
alter table envax.payment enable row level security;
alter table envax.allocation enable row level security;
create policy payment_read on envax.payment for select to authenticated using(envax.can_read_account(workspace_id,account_id));
create policy allocation_read on envax.allocation for select to authenticated using(envax.can_read_operations(workspace_id) and exists(select 1 from envax.payment p where p.workspace_id=allocation.workspace_id and p.id=allocation.payment_id));
-- Never expose the raw retry payload; it can include obligation identifiers.
grant select(workspace_id,id,account_id,direction,method,amount_minor,currency,occurred_at,created_at,created_by,idempotency_key) on envax.payment to authenticated;
grant select on envax.allocation to authenticated;
-- Initial double-entry cash subledger: cash/bank account against clearing.
-- Not the final general ledger; allocations are operational, not GL postings.
create view envax.cash_posting with (security_invoker=true) as
 select workspace_id,id as payment_id,account_id::text as ledger_account,currency,
 case when direction='in' then amount_minor else 0 end as debit_minor,
 case when direction='out' then amount_minor else 0 end as credit_minor from envax.payment
 union all
 select workspace_id,id,'payment_clearing',currency,
 case when direction='out' then amount_minor else 0 end,
 case when direction='in' then amount_minor else 0 end from envax.payment;
grant select on envax.cash_posting to authenticated;
-- Authorized operational balances, independently of account visibility.
-- This only reveals totals applied to obligations, never hidden bank account metadata.
create function public.envax_obligation_balances(p_workspace uuid)
returns table(id uuid, direction text, currency text, amount_minor bigint, paid_minor numeric, balance_minor numeric, payment_status text, due_date date)
language plpgsql stable security definer set search_path='' as $$
begin
 if not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 return query
 select o.id,o.direction,o.currency,o.amount_minor,coalesce(sum(a.amount_minor),0),o.amount_minor-coalesce(sum(a.amount_minor),0),
 case when coalesce(sum(a.amount_minor),0)=o.amount_minor then 'paid'
 when coalesce(sum(a.amount_minor),0)>0 then 'partial' else 'pending' end,o.due_date
 from envax.obligation o left join envax.allocation a on a.workspace_id=o.workspace_id and a.obligation_id=o.id
 where o.workspace_id=p_workspace group by o.workspace_id,o.id;
end $$;
-- Serialized per workspace. Only explicit manual bookkeeping here:
-- no automatic bank verification, no money transmission, no dispatch authority.
create function public.envax_record_payment(p_workspace uuid,p_account uuid,p_direction text,p_method text,p_amount bigint,p_currency text,p_occurred timestamptz,p_key uuid,p_allocations jsonb default '[]'::jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_payload jsonb; v_existing jsonb; v_actor uuid; v_currency text; v_kind text;
 v_item jsonb; v_oid uuid; v_amount bigint; v_total numeric:=0; v_allocated numeric; v_ob envax.obligation%rowtype; v_seen uuid[]:=array[]::uuid[];
begin
 if auth.uid() is null or not coalesce(envax.can_record_account(p_workspace,p_account),false) then raise exception 'FORBIDDEN'; end if;
 if p_key is null or p_occurred is null or p_amount is null or p_amount<=0 or p_direction is null or p_direction not in ('in','out') or p_method is null or p_method not in ('cash','transfer','card','cheque','other') or p_currency is null then raise exception 'INVALID_PAYMENT'; end if;
 if jsonb_typeof(p_allocations) is distinct from 'array' then raise exception 'INVALID_ALLOCATIONS'; end if;
 if jsonb_array_length(p_allocations)>100 then raise exception 'INVALID_ALLOCATIONS'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 if not coalesce(envax.can_record_account(p_workspace,p_account),false) then raise exception 'FORBIDDEN'; end if;
 select currency,kind into v_currency,v_kind from envax.account where workspace_id=p_workspace and id=p_account and active;
 if not found or v_currency is distinct from p_currency then raise exception 'ACCOUNT_OR_CURRENCY_MISMATCH'; end if;
 if (p_method='cash') is distinct from (v_kind='cash') then raise exception 'METHOD_ACCOUNT_MISMATCH'; end if;
 v_payload:=jsonb_build_object('account',p_account,'direction',p_direction,'method',p_method,'amount',p_amount,'currency',p_currency,'occurred',extract(epoch from p_occurred),'allocations',p_allocations);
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
  v_total:=v_total+v_amount;
  if v_total>p_amount then raise exception 'PAYMENT_OVERALLOCATION'; end if;
 end loop;
 insert into envax.payment(workspace_id,account_id,direction,method,amount_minor,currency,occurred_at,created_by,idempotency_key,request_payload)
 values(p_workspace,p_account,p_direction,p_method,p_amount,p_currency,p_occurred,auth.uid(),p_key,v_payload) returning id into v_id;
 for v_item in select value from jsonb_array_elements(p_allocations) loop
  insert into envax.allocation(workspace_id,payment_id,obligation_id,amount_minor) values(p_workspace,v_id,(v_item->>'obligation_id')::uuid,(v_item->>'amount_minor')::bigint);
 end loop;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'payment.manual_recorded',v_id);
 return v_id;
end $$;
revoke execute on function public.envax_obligation_balances(uuid),public.envax_record_payment(uuid,uuid,text,text,bigint,text,timestamptz,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.envax_obligation_balances(uuid),public.envax_record_payment(uuid,uuid,text,text,bigint,text,timestamptz,uuid,jsonb) to authenticated;
commit;
