-- ENVAX Pay migration 7: commercial operation registry, separate from obligations.
begin;

-- Existing envax_create_obligation rows intentionally keep these new registry
-- attributes NULL: this migration does not fabricate data or duplicate them.
alter table envax.operation
 add column amount_minor bigint,
 add column currency text,
 add column direction text,
 add column status text,
 add column idempotency_key uuid,
 add column request_payload jsonb;

alter table envax.operation drop constraint operation_kind_check;
alter table envax.operation add constraint operation_kind_check
 check(kind in ('sale','purchase','expense','service','refund','loan','other','order'));
alter table envax.operation add constraint operation_amount_positive
 check(amount_minor is null or amount_minor>0);
alter table envax.operation add constraint operation_currency_valid
 check(currency is null or currency ~ '^[A-Z]{3}$');
alter table envax.operation add constraint operation_direction_valid
 check(direction is null or direction in ('in','out'));
alter table envax.operation add constraint operation_status_valid
 check(status is null or status in ('open','completed','cancelled'));
alter table envax.operation add constraint operation_reference_length
 check(external_ref is null or length(trim(external_ref))<=120);
alter table envax.operation add constraint operation_idempotency_unique
 unique(workspace_id,idempotency_key);

create index operation_by_time on envax.operation(workspace_id,created_at desc,id desc);
create index operation_by_kind_status on envax.operation(workspace_id,kind,status,created_at desc);

-- Keep raw retry payload private; the public schema exposes it only to this RPC.
revoke all on envax.operation from authenticated,anon,public;
grant select(workspace_id,id,kind,condition,external_ref,counterparty_id,created_by,created_at,
 amount_minor,currency,direction,status,idempotency_key) on envax.operation to authenticated;
drop policy operation_read on envax.operation;
create policy operation_read on envax.operation for select to authenticated
 using(envax.can_read_operations(workspace_id));

create function public.envax_record_operation(
 p_workspace uuid,p_kind text,p_amount bigint,p_currency text,p_direction text,
 p_condition text,p_reference text,p_counterparty uuid,p_status text,p_key uuid
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 v_id uuid; v_existing envax.operation%rowtype; v_payload jsonb;
begin
 if auth.uid() is null or p_workspace is null or p_kind is null or p_amount is null or p_amount<=0
  or p_currency is null or p_currency !~ '^[A-Z]{3}$'
  or p_direction is null or p_direction not in ('in','out')
  or p_condition is null or p_condition not in ('cash','credit','prepaid')
  or p_status is null or p_status not in ('open','completed','cancelled')
  or p_key is null or (p_reference is not null and length(trim(p_reference))>120) then
  raise exception 'INVALID_OPERATION';
 end if;
 if p_kind not in ('sale','purchase','expense','service','refund','loan','other','order') then
  raise exception 'INVALID_OPERATION_KIND';
 end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then
  raise exception 'FORBIDDEN';
 end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then
  raise exception 'FORBIDDEN';
 end if;

 v_payload:=jsonb_build_object(
  'kind',p_kind,'amount_minor',p_amount,'currency',p_currency,'direction',p_direction,
  'condition',p_condition,'reference',nullif(trim(p_reference),''),'counterparty',p_counterparty,
  'status',p_status
 );
 select * into v_existing from envax.operation o
 where o.workspace_id=p_workspace and o.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload
   or v_existing.created_by is distinct from auth.uid() then
   raise exception 'IDEMPOTENCY_CONFLICT';
  end if;
  return v_existing.id;
 end if;

 insert into envax.operation(
  workspace_id,kind,condition,external_ref,counterparty_id,created_by,
  amount_minor,currency,direction,status,idempotency_key,request_payload
 ) values (
  p_workspace,p_kind,p_condition,nullif(trim(p_reference),''),p_counterparty,auth.uid(),
  p_amount,p_currency,p_direction,p_status,p_key,v_payload
 ) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'operation.recorded',v_id);
 return v_id;
end $$;

-- Remove the legacy write endpoint: every obligation creation now requires
-- an idempotency key. Existing operation and obligation rows are untouched.
revoke execute on function public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text)
 from public,anon,authenticated;
drop function public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text);

create function public.envax_create_obligation(
 p_workspace uuid,p_kind text,p_condition text,p_direction text,p_amount bigint,
 p_currency text,p_due date,p_reference text,p_key uuid
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 v_operation_id uuid; v_obligation_id uuid; v_existing envax.operation%rowtype;
 v_payload jsonb; v_reference text;
begin
 if auth.uid() is null or p_workspace is null or p_kind is null
  or p_kind not in ('sale','purchase','expense','service','refund','loan','other')
  or p_condition is null or p_condition not in ('cash','credit','prepaid')
  or p_direction is null or p_direction not in ('receivable','payable')
  or p_amount is null or p_amount<=0 or p_currency is null or p_currency !~ '^[A-Z]{3}$'
  or p_key is null or (p_reference is not null and length(trim(p_reference))>120) then
  raise exception 'INVALID_OBLIGATION';
 end if;
 if (p_kind='sale' and p_direction is distinct from 'receivable')
  or (p_kind in ('purchase','expense') and p_direction is distinct from 'payable') then
  raise exception 'DIRECTION_MISMATCH';
 end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then
  raise exception 'FORBIDDEN';
 end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then
  raise exception 'FORBIDDEN';
 end if;

 v_reference:=nullif(trim(p_reference),'');
 v_payload:=jsonb_build_object(
  'kind',p_kind,'condition',p_condition,'direction',p_direction,
  'amount_minor',p_amount,'currency',p_currency,'due_date',p_due,'reference',v_reference
 );
 select * into v_existing from envax.operation o
 where o.workspace_id=p_workspace and o.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload
   or v_existing.created_by is distinct from auth.uid() then
   raise exception 'IDEMPOTENCY_CONFLICT';
  end if;
  select ob.id into v_obligation_id from envax.obligation ob
  where ob.workspace_id=p_workspace and ob.operation_id=v_existing.id;
  if not found then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return v_obligation_id;
 end if;

 insert into envax.operation(
  workspace_id,kind,condition,external_ref,created_by,amount_minor,currency,
  direction,status,idempotency_key,request_payload
 ) values (
  p_workspace,p_kind,p_condition,v_reference,auth.uid(),p_amount,p_currency,
  case when p_direction='receivable' then 'in' else 'out' end,
  'open',p_key,v_payload
 ) returning id into v_operation_id;
 insert into envax.obligation(workspace_id,operation_id,direction,amount_minor,currency,due_date)
 values(p_workspace,v_operation_id,p_direction,p_amount,p_currency,p_due)
 returning id into v_obligation_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'obligation.created',v_obligation_id);
 return v_obligation_id;
end $$;

create function public.envax_list_operations(
 p_workspace uuid,p_limit integer default 50,p_before timestamptz default null,p_before_id uuid default null
) returns table(
 id uuid,kind text,amount_minor bigint,currency text,direction text,condition text,
 external_ref text,counterparty_id uuid,status text,created_by uuid,created_at timestamptz
)
language plpgsql stable security invoker set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 if (p_before is null) is distinct from (p_before_id is null) then raise exception 'INVALID_CURSOR'; end if;
 return query
 select o.id,o.kind,o.amount_minor,o.currency,o.direction,o.condition,o.external_ref,
  o.counterparty_id,o.status,o.created_by,o.created_at
 from envax.operation o
 where o.workspace_id=p_workspace
  and ((p_before is null and p_before_id is null) or (o.created_at,o.id)<(p_before,p_before_id))
 order by o.created_at desc,o.id desc
 limit least(200,greatest(1,coalesce(p_limit,50)));
end $$;

revoke execute on function public.envax_record_operation(uuid,text,bigint,text,text,text,text,uuid,text,uuid),
 public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text,uuid),
 public.envax_list_operations(uuid,integer,timestamptz,uuid) from public,anon,authenticated;
grant execute on function public.envax_record_operation(uuid,text,bigint,text,text,text,text,uuid,text,uuid),
 public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text,uuid),
 public.envax_list_operations(uuid,integer,timestamptz,uuid) to authenticated;

commit;
