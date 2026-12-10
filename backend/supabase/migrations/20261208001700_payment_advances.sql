-- ENVAX Pay migration 17: classify already-recorded, unapplied payments as advances.
-- This is a memo classification only; it creates no payment, obligation, operation,
-- income/expense or ledger posting.
begin;

create table envax.payment_advance (
 workspace_id uuid not null,
 id uuid not null default gen_random_uuid(),
 payment_id uuid not null,
 counterparty_id uuid not null,
 target_direction text not null check(target_direction in ('receivable','payable')),
 amount_minor bigint not null check(amount_minor>0),
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default clock_timestamp(),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,payment_id),
 unique(workspace_id,idempotency_key),
 foreign key(workspace_id,payment_id) references envax.payment(workspace_id,id),
 foreign key(workspace_id,counterparty_id) references envax.counterparty(workspace_id,id)
);
create index payment_advance_by_party on envax.payment_advance(workspace_id,counterparty_id,created_at desc,id);
alter table envax.payment_advance enable row level security;
create policy payment_advance_read on envax.payment_advance for select to authenticated
 using(envax.can_read_operations(workspace_id));
revoke all on envax.payment_advance from public,anon,authenticated;

create function envax.prevent_payment_advance_mutation() returns trigger
language plpgsql set search_path='' as $$
begin
 raise exception 'PAYMENT_ADVANCE_IMMUTABLE';
end $$;
create trigger payment_advance_immutable before update or delete on envax.payment_advance
 for each row execute function envax.prevent_payment_advance_mutation();
revoke execute on function envax.prevent_payment_advance_mutation() from public,anon,authenticated;

-- Any allocation after formalization must remain tied to the advance's active
-- counterparty and expected obligation direction, even if another writer bypasses
-- the normal RPC path.
create function envax.guard_payment_advance_allocation()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_advance envax.payment_advance%rowtype; v_active boolean; v_counterparty uuid; v_direction text;
begin
 select pa.* into v_advance from envax.payment_advance pa
 where pa.workspace_id=new.workspace_id and pa.payment_id=new.payment_id;
 if not found then return new; end if;
 select c.active into v_active from envax.counterparty c
 where c.workspace_id=v_advance.workspace_id and c.id=v_advance.counterparty_id;
 if not found or not coalesce(v_active,false) then raise exception 'PAYMENT_ADVANCE_COUNTERPARTY_INACTIVE'; end if;
 select op.counterparty_id,o.direction into v_counterparty,v_direction
 from envax.obligation o join envax.operation op
  on op.workspace_id=o.workspace_id and op.id=o.operation_id
 where o.workspace_id=new.workspace_id and o.id=new.obligation_id;
 if not found or v_counterparty is distinct from v_advance.counterparty_id then
  raise exception 'PAYMENT_ADVANCE_COUNTERPARTY_MISMATCH';
 end if;
 if v_direction is distinct from v_advance.target_direction then
  raise exception 'PAYMENT_ADVANCE_DIRECTION_MISMATCH';
 end if;
 return new;
end $$;
create trigger allocation_requires_advance_match
 before insert or update of workspace_id,payment_id,obligation_id on envax.allocation
 for each row execute function envax.guard_payment_advance_allocation();
revoke execute on function envax.guard_payment_advance_allocation() from public,anon,authenticated;

create function public.envax_register_payment_advance(
 p_workspace uuid,p_payment uuid,p_counterparty uuid,p_key uuid
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 v_payment envax.payment%rowtype; v_party envax.counterparty%rowtype;
 v_existing envax.payment_advance%rowtype; v_id uuid; v_payload jsonb;
 v_net_allocations numeric; v_unapplied numeric; v_direction text;
begin
 if auth.uid() is null or p_workspace is null or p_payment is null or p_counterparty is null or p_key is null then
  raise exception 'INVALID_PAYMENT_ADVANCE';
 end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 -- Serialize advance registration against payment recording, allocation and reversal RPCs.
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;

 v_payload:=jsonb_build_object('payment',p_payment,'counterparty',p_counterparty);
 select * into v_existing from envax.payment_advance pa
 where pa.workspace_id=p_workspace and pa.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload
   or v_existing.created_by is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return v_existing.id;
 end if;
 if exists(select 1 from envax.payment_advance pa
  where pa.workspace_id=p_workspace and pa.payment_id=p_payment) then
  raise exception 'PAYMENT_ADVANCE_EXISTS';
 end if;

 select * into v_payment from envax.payment p where p.workspace_id=p_workspace and p.id=p_payment;
 if not found then raise exception 'PAYMENT_NOT_FOUND'; end if;
 select * into v_party from envax.counterparty c
 where c.workspace_id=p_workspace and c.id=p_counterparty;
 if not found then raise exception 'COUNTERPARTY_NOT_FOUND'; end if;
 if not v_party.active then raise exception 'COUNTERPARTY_INACTIVE'; end if;

 select coalesce((select sum(a.amount_minor) from envax.allocation a
   where a.workspace_id=p_workspace and a.payment_id=p_payment),0)
  -coalesce((select sum(ar.amount_minor) from envax.allocation_reversal ar
   where ar.workspace_id=p_workspace and ar.payment_id=p_payment),0)
 into v_net_allocations;
 if v_net_allocations<>0 then raise exception 'PAYMENT_ADVANCE_HAS_NET_ALLOCATIONS'; end if;

 select v_payment.amount_minor
  -coalesce((select sum(pr.amount_minor) from envax.payment_reversal pr
   where pr.workspace_id=p_workspace and pr.payment_id=p_payment),0)
  -coalesce((select sum(a.amount_minor) from envax.allocation a
   where a.workspace_id=p_workspace and a.payment_id=p_payment),0)
  +coalesce((select sum(ar.amount_minor) from envax.allocation_reversal ar
   where ar.workspace_id=p_workspace and ar.payment_id=p_payment),0)
 into v_unapplied;
 if v_unapplied<=0 then raise exception 'PAYMENT_ADVANCE_NO_UNAPPLIED_BALANCE'; end if;
 v_direction:=case v_payment.direction when 'in' then 'receivable' else 'payable' end;
 insert into envax.payment_advance(
  workspace_id,payment_id,counterparty_id,target_direction,amount_minor,created_by,idempotency_key,request_payload
 ) values(p_workspace,p_payment,p_counterparty,v_direction,v_unapplied::bigint,auth.uid(),p_key,v_payload)
 returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'payment.advance_registered',v_id);
 return v_id;
end $$;

create function public.envax_list_payment_advances(p_workspace uuid,p_limit integer default 50)
returns table(
 advance_id uuid,payment_id uuid,counterparty_id uuid,counterparty_name text,target_direction text,
 currency text,amount_minor text,remaining_minor text,status text,created_at timestamptz
)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 return query
 with payment_totals as (
  select pa.workspace_id,pa.id as advance_id,pa.payment_id,pa.counterparty_id,pa.target_direction,
   pa.amount_minor,pa.created_at,p.account_id,p.currency,p.amount_minor as payment_amount,
   coalesce(pr.amount,0) as reversed_payment,
   coalesce(a.amount,0) as allocated,
   coalesce(ar.amount,0) as reversed_allocation
  from envax.payment_advance pa
  join envax.payment p on p.workspace_id=pa.workspace_id and p.id=pa.payment_id
  left join lateral (select sum(r.amount_minor) amount from envax.payment_reversal r
   where r.workspace_id=pa.workspace_id and r.payment_id=pa.payment_id) pr on true
  left join lateral (select sum(x.amount_minor) amount from envax.allocation x
   where x.workspace_id=pa.workspace_id and x.payment_id=pa.payment_id) a on true
  left join lateral (select sum(x.amount_minor) amount from envax.allocation_reversal x
   where x.workspace_id=pa.workspace_id and x.payment_id=pa.payment_id) ar on true
  where pa.workspace_id=p_workspace and envax.can_read_account(p_workspace,p.account_id)
 )
 select pt.advance_id,pt.payment_id,pt.counterparty_id,c.name,pt.target_direction,pt.currency,
  pt.amount_minor::text,
  greatest(0::numeric,pt.payment_amount-pt.reversed_payment-pt.allocated+pt.reversed_allocation)::text,
  case
   when pt.payment_amount-pt.reversed_payment<=0 then 'reversed'
   when greatest(0::numeric,pt.payment_amount-pt.reversed_payment-pt.allocated+pt.reversed_allocation)=0 then 'applied'
   when pt.allocated-pt.reversed_allocation>0 or pt.reversed_payment>0 then 'partially_applied'
   else 'available'
  end,
  pt.created_at
 from payment_totals pt join envax.counterparty c
  on c.workspace_id=pt.workspace_id and c.id=pt.counterparty_id
 order by pt.created_at desc,pt.advance_id
 limit least(200,greatest(1,coalesce(p_limit,50)));
end $$;

revoke execute on function public.envax_register_payment_advance(uuid,uuid,uuid,uuid),
 public.envax_list_payment_advances(uuid,integer) from public,anon,authenticated;
grant execute on function public.envax_register_payment_advance(uuid,uuid,uuid,uuid),
 public.envax_list_payment_advances(uuid,integer) to authenticated;

commit;
