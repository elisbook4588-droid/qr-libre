-- ENVAX Pay migration 11: privacy-scoped monthly expense budgets.
begin;

create table envax.budget (
 workspace_id uuid not null references envax.workspace(id),
 id uuid not null default gen_random_uuid(),
 category_id uuid not null,
 month_start date not null check(extract(day from month_start)=1),
 currency text not null check(currency ~ '^[A-Z]{3}$'),
 limit_minor bigint not null check(limit_minor>0),
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default clock_timestamp(),
 updated_by uuid not null references auth.users(id),
 updated_at timestamptz not null default clock_timestamp(),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,idempotency_key),
 unique(workspace_id,category_id,month_start,currency),
 foreign key(workspace_id,category_id) references envax.category(workspace_id,id)
);
create index budget_by_month on envax.budget(workspace_id,month_start desc,category_id);
alter table envax.budget enable row level security;
revoke all on envax.budget from public,anon,authenticated;

create function public.envax_create_budget(
 p_workspace uuid,p_category uuid,p_month date,p_amount bigint,p_currency text,p_key uuid
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_existing envax.budget%rowtype; v_payload jsonb; v_direction text;
begin
 if auth.uid() is null or p_workspace is null or p_category is null or p_month is null
  or p_amount is null or p_amount<=0 or p_currency is null or p_currency !~ '^[A-Z]{3}$' or p_key is null
  or extract(day from p_month)<>1 then raise exception 'INVALID_BUDGET'; end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 select c.direction into v_direction from envax.category c
 where c.workspace_id=p_workspace and c.id=p_category and c.active;
 if not found then
  if exists(select 1 from envax.category c where c.workspace_id=p_workspace and c.id=p_category) then
   raise exception 'CATEGORY_INACTIVE';
  end if;
  raise exception foreign_key_violation using message='CATEGORY_NOT_FOUND';
 end if;
 if v_direction not in ('expense','both') then raise exception 'BUDGET_CATEGORY_NOT_EXPENSE'; end if;
 v_payload:=jsonb_build_object('category_id',p_category,'month_start',p_month,'limit_minor',p_amount,'currency',p_currency);
 select * into v_existing from envax.budget b where b.workspace_id=p_workspace and b.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload or v_existing.created_by is distinct from auth.uid() then
   raise exception 'IDEMPOTENCY_CONFLICT';
  end if;
  return v_existing.id;
 end if;
 if exists(select 1 from envax.budget b where b.workspace_id=p_workspace and b.category_id=p_category
  and b.month_start=p_month and b.currency=p_currency) then raise exception 'BUDGET_MONTH_EXISTS'; end if;
 insert into envax.budget(workspace_id,category_id,month_start,currency,limit_minor,created_by,updated_by,idempotency_key,request_payload)
 values(p_workspace,p_category,p_month,p_currency,p_amount,auth.uid(),auth.uid(),p_key,v_payload) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'budget.created',v_id);
 return v_id;
end $$;

create function public.envax_update_budget(p_workspace uuid,p_budget uuid,p_amount bigint)
returns void language plpgsql security definer set search_path='' as $$
declare v_count integer; v_id uuid;
begin
 if auth.uid() is null or p_workspace is null or p_budget is null or p_amount is null or p_amount<=0 then
  raise exception 'INVALID_BUDGET';
 end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 update envax.budget b set limit_minor=p_amount,updated_by=auth.uid(),updated_at=clock_timestamp()
 where b.workspace_id=p_workspace and b.id=p_budget returning b.id into v_id;
 get diagnostics v_count=row_count;
 if v_count=0 then raise exception 'BUDGET_NOT_FOUND'; end if;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'budget.updated',v_id);
end $$;

create function public.envax_list_budgets(p_workspace uuid)
returns table(budget_id uuid,category_id uuid,category_name text,month_start date,currency text,
 limit_minor bigint,actual_minor numeric,remaining_minor numeric,created_at timestamptz,updated_at timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 return query
 select b.id,b.category_id,c.name,b.month_start,b.currency,b.limit_minor,
  coalesce(actual.amount,0),b.limit_minor-coalesce(actual.amount,0),b.created_at,b.updated_at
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

revoke execute on function public.envax_create_budget(uuid,uuid,date,bigint,text,uuid),
 public.envax_update_budget(uuid,uuid,bigint),public.envax_list_budgets(uuid) from public,anon,authenticated;
grant execute on function public.envax_create_budget(uuid,uuid,date,bigint,text,uuid),
 public.envax_update_budget(uuid,uuid,bigint),public.envax_list_budgets(uuid) to authenticated;

commit;

