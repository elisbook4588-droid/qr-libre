-- ENVAX Pay migration 12: read-only audit history for workspace verifiers.
begin;

drop policy audit_read on envax.audit_event;
create policy audit_read on envax.audit_event for select to authenticated
 using(envax.role_in(workspace_id) in ('owner','admin','verifier'));

create function public.envax_list_audit_events(
 p_workspace uuid,p_limit integer default 50,p_before timestamptz default null,p_before_id text default null
) returns table(event_id text,actor_id uuid,action text,entity_id uuid,created_at timestamptz)
language plpgsql stable security invoker set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','verifier'),false) then
  raise exception 'FORBIDDEN';
 end if;
 if (p_before is null) is distinct from (p_before_id is null)
  or (p_before_id is not null and (p_before_id !~ '^[0-9]{1,19}$'
   or p_before_id::numeric>9223372036854775807)) then raise exception 'INVALID_CURSOR'; end if;
 return query
 select e.id::text,e.actor_id,e.action,e.entity_id,e.created_at
 from envax.audit_event e
 where e.workspace_id=p_workspace
  and ((p_before is null and p_before_id is null) or
   (p_before is not null and p_before_id is not null and (e.created_at,e.id)<(p_before,p_before_id::bigint)))
 order by e.created_at desc,e.id desc limit least(200,greatest(1,coalesce(p_limit,50)));
end $$;

revoke execute on function public.envax_list_audit_events(uuid,integer,timestamptz,text) from public,anon,authenticated;
grant execute on function public.envax_list_audit_events(uuid,integer,timestamptz,text) to authenticated;

commit;
