-- ENVAX Pay migration 9: auditable, workspace-scoped counterparties.
begin;

alter table envax.counterparty
 add column active boolean not null default true,
 add column created_by uuid references auth.users(id),
 add column created_at timestamptz,
 add column idempotency_key uuid,
 add column request_payload jsonb;
alter table envax.counterparty alter column created_at set default clock_timestamp();

alter table envax.counterparty
 add constraint counterparty_idempotency_unique unique(workspace_id,idempotency_key);
create index counterparty_by_name on envax.counterparty(workspace_id,lower(name),id);

-- Keep retries confidential; authenticated clients use the scoped directory RPC.
revoke all on envax.counterparty from authenticated,anon,public;
grant select(workspace_id,id,name,kind,active,created_at) on envax.counterparty to authenticated;
drop policy party_read on envax.counterparty;
create policy party_read on envax.counterparty for select to authenticated
 using(envax.can_read_operations(workspace_id));

create function public.envax_list_counterparties(p_workspace uuid)
returns table(counterparty_id uuid,name text,kind text,active boolean,created_at timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or p_workspace is null or not envax.can_read_operations(p_workspace) then
  raise exception 'FORBIDDEN';
 end if;
 return query
 select c.id,c.name,c.kind,c.active,c.created_at
 from envax.counterparty c
 where c.workspace_id=p_workspace
 order by lower(c.name),c.id;
end $$;

create function public.envax_create_counterparty(
 p_workspace uuid,p_name text,p_kind text,p_key uuid
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 v_id uuid; v_existing envax.counterparty%rowtype; v_payload jsonb; v_name text;
begin
 if auth.uid() is null or p_workspace is null or p_name is null or p_kind is null or p_key is null then
  raise exception 'INVALID_COUNTERPARTY';
 end if;
 v_name:=trim(p_name);
 if length(v_name) not between 1 and 180 then raise exception 'INVALID_COUNTERPARTY'; end if;
 if p_kind not in ('customer','supplier','employee','courier','personal','other') then
  raise exception 'INVALID_COUNTERPARTY_KIND';
 end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then
  raise exception 'FORBIDDEN';
 end if;
 -- Serialize workspace-scoped key checks, including concurrent first attempts.
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then
  raise exception 'FORBIDDEN';
 end if;
 v_payload:=jsonb_build_object('name',v_name,'kind',p_kind);
 select * into v_existing from envax.counterparty c
 where c.workspace_id=p_workspace and c.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload
   or v_existing.created_by is distinct from auth.uid() then
   raise exception 'IDEMPOTENCY_CONFLICT';
  end if;
  return v_existing.id;
 end if;
 insert into envax.counterparty(workspace_id,name,kind,created_by,idempotency_key,request_payload)
 values(p_workspace,v_name,p_kind,auth.uid(),p_key,v_payload)
 returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'counterparty.created',v_id);
 return v_id;
end $$;

create function public.envax_deactivate_counterparty(p_workspace uuid,p_counterparty uuid)
returns void
language plpgsql security definer set search_path='' as $$
declare v_changed integer;
begin
 if auth.uid() is null or p_workspace is null or p_counterparty is null
  or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then
  raise exception 'FORBIDDEN';
 end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then
  raise exception 'FORBIDDEN';
 end if;
 update envax.counterparty c set active=false
 where c.workspace_id=p_workspace and c.id=p_counterparty and c.active;
 get diagnostics v_changed=row_count;
 if v_changed=0 and not exists(
  select 1 from envax.counterparty c where c.workspace_id=p_workspace and c.id=p_counterparty
 ) then raise exception 'COUNTERPARTY_NOT_FOUND'; end if;
 if v_changed=1 then
  insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
  values(p_workspace,auth.uid(),'counterparty.deactivated',p_counterparty);
 end if;
end $$;

-- Block new operation references to a deactivated party, while leaving the
-- composite FK authoritative for missing and cross-workspace identifiers.
create function envax.require_active_operation_counterparty()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.counterparty_id is not null and exists(
  select 1 from envax.counterparty c
  where c.workspace_id=new.workspace_id and c.id=new.counterparty_id and not c.active
 ) then
  raise exception 'COUNTERPARTY_INACTIVE';
 end if;
 return new;
end $$;
create trigger operation_requires_active_counterparty
 before insert or update of workspace_id,counterparty_id on envax.operation
 for each row execute function envax.require_active_operation_counterparty();

revoke execute on function public.envax_list_counterparties(uuid),
 public.envax_create_counterparty(uuid,text,text,uuid),
 public.envax_deactivate_counterparty(uuid,uuid) from public,anon,authenticated;
grant execute on function public.envax_list_counterparties(uuid),
 public.envax_create_counterparty(uuid,text,text,uuid),
 public.envax_deactivate_counterparty(uuid,uuid) to authenticated;

commit;
