-- ENVAX Pay migration 14: immutable due-date schedules derived from obligation allocations.
begin;

create table envax.installment_schedule (
 workspace_id uuid not null references envax.workspace(id),
 id uuid not null default gen_random_uuid(),
 obligation_id uuid not null,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,obligation_id),
 unique(workspace_id,idempotency_key),
 foreign key(workspace_id,obligation_id) references envax.obligation(workspace_id,id)
);

create table envax.installment (
 workspace_id uuid not null,
 schedule_id uuid not null,
 installment_number integer not null check(installment_number>0),
 due_date date not null,
 amount_minor bigint not null check(amount_minor>0),
 primary key(workspace_id,schedule_id,installment_number),
 foreign key(workspace_id,schedule_id) references envax.installment_schedule(workspace_id,id)
);

create index installment_schedule_due_date
 on envax.installment(workspace_id,due_date,schedule_id,installment_number);

alter table envax.installment_schedule enable row level security;
alter table envax.installment enable row level security;

create policy installment_schedule_read on envax.installment_schedule for select to authenticated
 using(envax.can_read_operations(workspace_id));
create policy installment_read on envax.installment for select to authenticated
 using(envax.can_read_operations(workspace_id) and exists(
  select 1 from envax.installment_schedule s
  where s.workspace_id=installment.workspace_id and s.id=installment.schedule_id));

grant select(workspace_id,id,obligation_id,created_by,created_at) on envax.installment_schedule to authenticated;
grant select on envax.installment to authenticated;
revoke insert,update,delete,truncate,references,trigger on envax.installment_schedule,envax.installment from public,anon,authenticated;

create function envax.prevent_installment_history_mutation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 raise exception 'INSTALLMENT_HISTORY_IMMUTABLE';
end $$;

create trigger installment_schedule_immutable before update or delete on envax.installment_schedule
 for each row execute function envax.prevent_installment_history_mutation();
create trigger installment_immutable before update or delete on envax.installment
 for each row execute function envax.prevent_installment_history_mutation();
revoke execute on function envax.prevent_installment_history_mutation() from public,anon,authenticated;

create function public.envax_create_installment_schedule(
 p_workspace uuid,p_obligation uuid,p_installments jsonb,p_key uuid
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 v_id uuid; v_payload jsonb; v_existing envax.installment_schedule%rowtype;
 v_obligation envax.obligation%rowtype; v_item jsonb; v_due date; v_previous_due date;
 v_amount bigint; v_total numeric:=0; v_number integer:=0;
begin
 if auth.uid() is null or p_workspace is null or p_obligation is null or p_key is null
  or p_installments is null or jsonb_typeof(p_installments) is distinct from 'array' then
  raise exception 'INVALID_INSTALLMENTS';
 end if;
 if jsonb_array_length(p_installments)<1 or jsonb_array_length(p_installments)>120 then
  raise exception 'INVALID_INSTALLMENTS';
 end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;

 -- Serialize schedule creation with other financial writes in this workspace.
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 select * into v_obligation from envax.obligation o
  where o.workspace_id=p_workspace and o.id=p_obligation for key share;
 if not found then raise exception 'OBLIGATION_NOT_FOUND'; end if;

 v_payload:=jsonb_build_object('obligation_id',p_obligation,'installments',p_installments);
 select * into v_existing from envax.installment_schedule s
  where s.workspace_id=p_workspace and s.idempotency_key=p_key;
 if found then
  if v_existing.obligation_id is distinct from p_obligation
   or v_existing.request_payload is distinct from v_payload
   or v_existing.created_by is distinct from auth.uid() then
   raise exception 'IDEMPOTENCY_CONFLICT';
  end if;
  return v_existing.id;
 end if;

 if exists(select 1 from envax.installment_schedule s
  where s.workspace_id=p_workspace and s.obligation_id=p_obligation) then
  raise exception 'DUPLICATE_SCHEDULE';
 end if;

 foreach v_item in array array(select jsonb_array_elements(p_installments)) loop
  if jsonb_typeof(v_item) is distinct from 'object'
   or v_item-'due_date'-'amount_minor'<>'{}'::jsonb
   or jsonb_typeof(v_item->'due_date') is distinct from 'string'
   or (v_item->>'due_date') !~ '^\d{4}-\d{2}-\d{2}$'
   or jsonb_typeof(v_item->'amount_minor') is distinct from 'number'
   or (v_item->>'amount_minor') !~ '^[0-9]+$' then
   raise exception 'INVALID_INSTALLMENTS';
  end if;
  begin
   v_due:=(v_item->>'due_date')::date;
   v_amount:=(v_item->>'amount_minor')::bigint;
  exception when invalid_text_representation or datetime_field_overflow or numeric_value_out_of_range then
   raise exception 'INVALID_INSTALLMENTS';
  end;
  if v_amount<=0 then raise exception 'INVALID_INSTALLMENTS'; end if;
  if v_previous_due is not null and v_due<v_previous_due then raise exception 'INSTALLMENT_DATE_ORDER'; end if;
  v_previous_due:=v_due;
  v_total:=v_total+v_amount;
  v_number:=v_number+1;
 end loop;
 if v_total<>v_obligation.amount_minor then raise exception 'INSTALLMENT_TOTAL_MISMATCH'; end if;

 insert into envax.installment_schedule(workspace_id,obligation_id,created_by,idempotency_key,request_payload)
 values(p_workspace,p_obligation,auth.uid(),p_key,v_payload) returning id into v_id;
 v_number:=0;
 foreach v_item in array array(select jsonb_array_elements(p_installments)) loop
  v_number:=v_number+1;
  insert into envax.installment(workspace_id,schedule_id,installment_number,due_date,amount_minor)
  values(p_workspace,v_id,v_number,(v_item->>'due_date')::date,(v_item->>'amount_minor')::bigint);
 end loop;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'installment_schedule.created',v_id);
 return v_id;
end $$;

create function public.envax_list_installment_schedules(p_workspace uuid,p_limit int default 50)
returns table(
 schedule_id uuid,obligation_id uuid,direction text,reference text,currency text,
 installment_number int,due_date date,amount_minor bigint,paid_minor numeric,
 balance_minor numeric,status text,created_at timestamptz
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
  ir.installment_number,ir.due_date,ir.amount_minor,ip.paid_minor,
  ir.amount_minor::numeric-ip.paid_minor,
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

revoke execute on function public.envax_create_installment_schedule(uuid,uuid,jsonb,uuid),
 public.envax_list_installment_schedules(uuid,int) from public,anon,authenticated;
grant execute on function public.envax_create_installment_schedule(uuid,uuid,jsonb,uuid),
 public.envax_list_installment_schedules(uuid,int) to authenticated;

commit;
