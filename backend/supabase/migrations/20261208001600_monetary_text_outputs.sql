-- ENVAX Pay migration 16: preserve integer minor-unit precision over JSON APIs.
-- PostgreSQL's bigint/numeric JSON values become JS Number through JSON.parse.
-- Return all monetary read fields as plain base-10 integer text instead.
-- These RPCs have no database-function dependents; DROP without CASCADE is
-- deliberate so any unexpected dependency aborts this migration safely.
begin;

revoke execute on function public.envax_list_payments(uuid,integer,timestamptz,uuid),
 public.envax_obligation_balances(uuid),
 public.envax_list_operations(uuid,integer,timestamptz,uuid),
 public.envax_list_account_postings(uuid,integer),
 public.envax_list_budgets(uuid),
 public.envax_list_account_balances(uuid),
 public.envax_list_installment_schedules(uuid,integer)
 from public,anon,authenticated;

drop function public.envax_list_payments(uuid,integer,timestamptz,uuid);
drop function public.envax_obligation_balances(uuid);
drop function public.envax_list_operations(uuid,integer,timestamptz,uuid);
drop function public.envax_list_account_postings(uuid,integer);
drop function public.envax_list_budgets(uuid);
drop function public.envax_list_account_balances(uuid);
drop function public.envax_list_installment_schedules(uuid,integer);

create function public.envax_list_payments(
 p_workspace uuid,p_limit integer default 50,p_before timestamptz default null,p_before_id uuid default null
) returns table(
 id uuid,account_id uuid,direction text,method text,amount_minor text,currency text,
 occurred_at timestamptz,unapplied_minor text,category_id uuid
)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or envax.role_in(p_workspace) is null then raise exception 'FORBIDDEN'; end if;
 return query
 select p.id,p.account_id,p.direction,p.method,p.amount_minor::text,p.currency,p.occurred_at,
  case when envax.can_read_operations(p_workspace) then
   (p.amount_minor-coalesce(pr.reversed_minor,0)-coalesce(a.allocated_minor,0)+coalesce(ar.reversed_minor,0))::text
   else null::text end,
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

create function public.envax_obligation_balances(p_workspace uuid)
returns table(
 id uuid,direction text,currency text,amount_minor text,paid_minor text,balance_minor text,
 payment_status text,due_date date,category_id uuid
)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 return query
 select o.id,o.direction,o.currency,o.amount_minor::text,
  coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0)::text,
  (o.amount_minor-coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0))::text,
  case when coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0)=o.amount_minor then 'paid'
   when coalesce(sum(a.amount_minor-coalesce(ar.reversed_minor,0)),0)>0 then 'partial' else 'pending' end,
  o.due_date,op.category_id
 from envax.obligation o join envax.operation op on op.workspace_id=o.workspace_id and op.id=o.operation_id
 left join envax.allocation a on a.workspace_id=o.workspace_id and a.obligation_id=o.id
 left join lateral (select sum(r.amount_minor) reversed_minor from envax.allocation_reversal r
  where r.workspace_id=a.workspace_id and r.payment_id=a.payment_id and r.obligation_id=a.obligation_id) ar on true
 where o.workspace_id=p_workspace group by o.workspace_id,o.id,op.category_id;
end $$;

create function public.envax_list_operations(
 p_workspace uuid,p_limit integer default 50,p_before timestamptz default null,p_before_id uuid default null
) returns table(
 id uuid,kind text,amount_minor text,currency text,direction text,condition text,
 external_ref text,counterparty_id uuid,status text,created_by uuid,created_at timestamptz,category_id uuid
)
language plpgsql stable security invoker set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 if (p_before is null) is distinct from (p_before_id is null) then raise exception 'INVALID_CURSOR'; end if;
 return query select o.id,o.kind,o.amount_minor::text,o.currency,o.direction,o.condition,o.external_ref,
  o.counterparty_id,o.status,o.created_by,o.created_at,o.category_id
 from envax.operation o where o.workspace_id=p_workspace
  and ((p_before is null and p_before_id is null) or (o.created_at,o.id)<(p_before,p_before_id))
 order by o.created_at desc,o.id desc limit least(200,greatest(1,coalesce(p_limit,50)));
end $$;

create function public.envax_list_account_postings(p_workspace uuid,p_limit integer default 100)
returns table(
 movement_id uuid,movement_type text,ledger_account text,account_id uuid,currency text,
 debit_minor text,credit_minor text,occurred_at timestamptz
)
language sql stable security invoker set search_path='' as $$
 select p.movement_id,p.movement_type,p.ledger_account,p.account_id,p.currency,
  p.debit_minor::text,p.credit_minor::text,p.occurred_at
 from envax.account_posting p where p.workspace_id=p_workspace
 order by p.occurred_at desc,p.movement_id,p.ledger_account
 limit least(500,greatest(1,coalesce(p_limit,100)))
$$;

create function public.envax_list_budgets(p_workspace uuid)
returns table(
 budget_id uuid,category_id uuid,category_name text,month_start date,currency text,
 limit_minor text,actual_minor text,remaining_minor text,created_at timestamptz,updated_at timestamptz
)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 return query
 select b.id,b.category_id,c.name,b.month_start,b.currency,b.limit_minor::text,
  coalesce(actual.amount,0)::text,(b.limit_minor-coalesce(actual.amount,0))::text,b.created_at,b.updated_at
 from envax.budget b join envax.category c on c.workspace_id=b.workspace_id and c.id=b.category_id
 left join lateral (
  select sum(p.amount_minor-coalesce(reversed.amount,0)) as amount
  from envax.payment p
  left join lateral (
   select sum(r.amount_minor) as amount from envax.payment_reversal r
   where r.workspace_id=p.workspace_id and r.payment_id=p.id
  ) reversed on true
  where p.workspace_id=b.workspace_id and p.category_id=b.category_id and p.direction='out'
   and p.currency=b.currency
   and p.occurred_at >= (b.month_start::timestamp at time zone 'America/Bogota')
   and p.occurred_at < ((b.month_start+interval '1 month')::timestamp at time zone 'America/Bogota')
 ) actual on true
 where b.workspace_id=p_workspace
 order by b.month_start desc,lower(c.name),b.currency;
end $$;

create function public.envax_list_account_balances(p_workspace uuid)
returns table(
 account_id uuid,label text,kind text,currency text,initialized boolean,
 opening_minor text,balance_minor text,as_of timestamptz
)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or envax.role_in(p_workspace) is null then raise exception 'FORBIDDEN'; end if;
 return query
 select a.id,a.label,a.kind,a.currency,(o.id is not null),o.amount_minor::text,
  case when o.id is null then null::text else coalesce(b.net_minor,0)::text end,
  statement_timestamp()
 from envax.account a
 left join envax.account_opening o on o.workspace_id=a.workspace_id and o.account_id=a.id
 left join lateral (
  select sum(p.debit_minor-p.credit_minor) as net_minor from envax.account_posting p
  where p.workspace_id=a.workspace_id and p.account_id=a.id and p.occurred_at<=statement_timestamp()
 ) b on true
 where a.workspace_id=p_workspace and envax.can_read_account(p_workspace,a.id)
 order by lower(a.label),a.id;
end $$;

create function public.envax_list_installment_schedules(p_workspace uuid,p_limit integer default 50)
returns table(
 schedule_id uuid,obligation_id uuid,direction text,reference text,currency text,
 installment_number integer,due_date date,amount_minor text,paid_minor text,
 balance_minor text,status text,created_at timestamptz
)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 return query
 with active_allocations as (
  select a.workspace_id,a.obligation_id,p.id as payment_id,p.occurred_at,
   greatest(0::numeric,a.amount_minor-coalesce(sum(ar.amount_minor),0)) as active_minor
  from envax.allocation a
  join envax.payment p on p.workspace_id=a.workspace_id and p.id=a.payment_id
  left join envax.allocation_reversal ar on ar.workspace_id=a.workspace_id
   and ar.payment_id=a.payment_id and ar.obligation_id=a.obligation_id
  where a.workspace_id=p_workspace
  group by a.workspace_id,a.obligation_id,p.id,p.occurred_at,a.amount_minor
 ), ordered_allocations as (
  select aa.*,
   sum(aa.active_minor) over(partition by aa.workspace_id,aa.obligation_id
    order by aa.occurred_at,aa.payment_id rows between unbounded preceding and current row)-aa.active_minor as start_minor,
   sum(aa.active_minor) over(partition by aa.workspace_id,aa.obligation_id
    order by aa.occurred_at,aa.payment_id rows between unbounded preceding and current row) as end_minor
  from active_allocations aa where aa.active_minor>0
 ), installment_ranges as (
  select i.workspace_id,i.schedule_id,i.installment_number,i.due_date,i.amount_minor,
   coalesce(sum(i.amount_minor) over(partition by i.workspace_id,i.schedule_id
    order by i.installment_number rows between unbounded preceding and 1 preceding),0)::numeric as start_minor,
   sum(i.amount_minor) over(partition by i.workspace_id,i.schedule_id
    order by i.installment_number rows between unbounded preceding and current row)::numeric as end_minor
  from envax.installment i where i.workspace_id=p_workspace
 ), installment_paid as (
  select ir.workspace_id,ir.schedule_id,ir.installment_number,
   coalesce(sum(case when oa.payment_id is null then 0::numeric
    else greatest(0::numeric,least(ir.end_minor,oa.end_minor)-greatest(ir.start_minor,oa.start_minor)) end),0) as paid_minor
  from installment_ranges ir
  left join ordered_allocations oa on oa.workspace_id=ir.workspace_id
   and oa.obligation_id=(select s.obligation_id from envax.installment_schedule s
    where s.workspace_id=ir.workspace_id and s.id=ir.schedule_id)
   and oa.end_minor>ir.start_minor and oa.start_minor<ir.end_minor
  group by ir.workspace_id,ir.schedule_id,ir.installment_number
 )
 select s.id,s.obligation_id,o.direction,op.external_ref,o.currency,
  ir.installment_number,ir.due_date,ir.amount_minor::text,ip.paid_minor::text,
  (ir.amount_minor::numeric-ip.paid_minor)::text,
  case when ip.paid_minor=ir.amount_minor then 'paid'
   when ip.paid_minor>0 then 'partial'
   when ir.due_date<current_date then 'overdue' else 'pending' end,
  s.created_at
 from envax.installment_schedule s
 join envax.obligation o on o.workspace_id=s.workspace_id and o.id=s.obligation_id
 join envax.operation op on op.workspace_id=o.workspace_id and op.id=o.operation_id
 join installment_ranges ir on ir.workspace_id=s.workspace_id and ir.schedule_id=s.id
 join installment_paid ip on ip.workspace_id=ir.workspace_id and ip.schedule_id=ir.schedule_id
  and ip.installment_number=ir.installment_number
 where s.workspace_id=p_workspace
 order by s.created_at desc,s.id,ir.installment_number
 limit least(500,greatest(1,coalesce(p_limit,50)));
end $$;

revoke execute on function public.envax_list_payments(uuid,integer,timestamptz,uuid),
 public.envax_obligation_balances(uuid),
 public.envax_list_operations(uuid,integer,timestamptz,uuid),
 public.envax_list_account_postings(uuid,integer),
 public.envax_list_budgets(uuid),
 public.envax_list_account_balances(uuid),
 public.envax_list_installment_schedules(uuid,integer)
 from public,anon,authenticated;

grant execute on function public.envax_list_payments(uuid,integer,timestamptz,uuid),
 public.envax_obligation_balances(uuid),
 public.envax_list_operations(uuid,integer,timestamptz,uuid),
 public.envax_list_account_postings(uuid,integer),
 public.envax_list_budgets(uuid),
 public.envax_list_account_balances(uuid),
 public.envax_list_installment_schedules(uuid,integer) to authenticated;

commit;
