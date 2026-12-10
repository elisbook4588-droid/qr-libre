-- Owner/admin-only directory for managing memberships and pending invitations.
begin;

-- Preserve unknown historical join times; only new memberships receive a timestamp.
alter table envax.member add column joined_at timestamptz;
alter table envax.member alter column joined_at set default clock_timestamp();

create function public.envax_list_members(p_workspace uuid)
returns table(user_id uuid,email text,role text,active boolean,joined_at timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then
  raise exception 'FORBIDDEN';
 end if;
 return query
 select m.user_id,coalesce(u.email,'')::text,m.role,m.active,m.joined_at
 from envax.member m
 left join auth.users u on u.id=m.user_id
 where m.workspace_id=p_workspace
 order by (m.role='owner') desc,m.joined_at nulls first,m.user_id;
end $$;

create function public.envax_list_invitations(p_workspace uuid)
returns table(invitation_id uuid,email text,role text,created_at timestamptz,expires_at timestamptz,created_by uuid)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then
  raise exception 'FORBIDDEN';
 end if;
 if exists(select 1 from envax.workspace w where w.id=p_workspace and w.kind='personal') then
  raise exception 'PERSONAL_PRIVATE';
 end if;
 return query
 select i.id,i.email_normalized,i.role,i.created_at,i.expires_at,i.created_by
 from envax.workspace_invitation i
 where i.workspace_id=p_workspace and i.accepted_at is null and i.revoked_at is null
 order by i.created_at desc,i.id desc;
end $$;

revoke execute on function public.envax_list_members(uuid),public.envax_list_invitations(uuid)
 from public,anon,authenticated;
grant execute on function public.envax_list_members(uuid),public.envax_list_invitations(uuid)
 to authenticated;

commit;
