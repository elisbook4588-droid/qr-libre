-- ENVAX Pay migration 6: verified, single-use workspace invitations and role administration.
begin;

create table envax.workspace_invitation (
 workspace_id uuid not null references envax.workspace(id),
 id uuid not null default gen_random_uuid(),
 email_normalized text not null check(length(email_normalized) between 3 and 320),
 role text not null check(role in ('admin','cashier','seller','verifier','accountant','collector','announcer')),
 token_hash bytea not null check(octet_length(token_hash)=32),
 expires_at timestamptz not null,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 accepted_at timestamptz,
 accepted_by uuid references auth.users(id),
 revoked_at timestamptz,
 revoked_by uuid references auth.users(id),
 primary key(workspace_id,id),
 unique(id),
 unique(token_hash),
 check((accepted_at is null)=(accepted_by is null)),
 check((revoked_at is null)=(revoked_by is null)),
 check(not (accepted_at is not null and revoked_at is not null))
);
create unique index workspace_invitation_one_pending_per_email
 on envax.workspace_invitation(workspace_id,email_normalized)
 where accepted_at is null and revoked_at is null;
create index workspace_invitation_by_expiry
 on envax.workspace_invitation(workspace_id,expires_at)
 where accepted_at is null and revoked_at is null;
alter table envax.workspace_invitation enable row level security;
-- Invitation rows (especially token hashes) are accessible only through audited RPCs.

create function public.envax_create_invitation(
 p_workspace uuid,p_email text,p_role text,p_valid_for interval default interval '7 days'
) returns table(invitation_id uuid,invitation_token text,expires_at timestamptz)
language plpgsql security definer set search_path='' as $$
declare
 v_actor_role text; v_workspace_kind text; v_email text; v_token text; v_hash bytea;
 v_id uuid; v_expires timestamptz;
begin
 if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;
 v_actor_role:=envax.role_in(p_workspace);
 if v_actor_role is null or v_actor_role not in ('owner','admin') then raise exception 'FORBIDDEN'; end if;
 if p_role is null or p_role not in ('admin','cashier','seller','verifier','accountant','collector','announcer') then
  raise exception 'INVALID_ROLE';
 end if;
 if p_valid_for is null or p_valid_for<=interval '0 seconds' or p_valid_for>interval '30 days' then
  raise exception 'INVALID_EXPIRY';
 end if;
 if v_actor_role='admin' and p_role='admin' then raise exception 'FORBIDDEN'; end if;
 v_email:=lower(btrim(p_email));
 if v_email is null or length(v_email) not between 3 and 320 or v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
  raise exception 'INVALID_EMAIL';
 end if;

 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found then raise exception 'FORBIDDEN'; end if;
 v_actor_role:=envax.role_in(p_workspace);
 if v_actor_role is null or v_actor_role not in ('owner','admin') or (v_actor_role='admin' and p_role='admin') then
  raise exception 'FORBIDDEN';
 end if;
 select w.kind into v_workspace_kind from envax.workspace w where w.id=p_workspace;
 if v_workspace_kind='personal' then raise exception 'PERSONAL_PRIVATE'; end if;
 -- Do not keep multiple live invitations for the same address; expired ones are
 -- closed before the partial unique constraint is exercised.
 with revoked as (
  update envax.workspace_invitation i set revoked_at=now(),revoked_by=auth.uid()
  where i.workspace_id=p_workspace and i.email_normalized=v_email
   and i.accepted_at is null and i.revoked_at is null
  returning i.id
 )
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 select p_workspace,auth.uid(),'invitation.superseded',r.id from revoked r;
 -- 3 independent UUIDs provide ample token entropy without an extension/runtime dependency.
 v_token:=replace(pg_catalog.gen_random_uuid()::text,'-','')||
  replace(pg_catalog.gen_random_uuid()::text,'-','')||
  replace(pg_catalog.gen_random_uuid()::text,'-','');
 v_hash:=extensions.digest(convert_to(v_token,'UTF8'),'sha256');
 v_expires:=clock_timestamp()+p_valid_for;
 insert into envax.workspace_invitation(workspace_id,email_normalized,role,token_hash,expires_at,created_by)
 values(p_workspace,v_email,p_role,v_hash,v_expires,auth.uid()) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'invitation.created',v_id);
 return query select v_id,v_token,v_expires;
end $$;

create function public.envax_accept_invitation(p_invitation uuid,p_token text) returns uuid
language plpgsql security definer set search_path='' as $$
declare v_invitation envax.workspace_invitation%rowtype; v_email text; v_verified boolean;
 v_workspace_kind text;
begin
 if auth.uid() is null or p_invitation is null or p_token is null or length(p_token) not between 64 and 192 then
  raise exception 'INVALID_INVITATION';
 end if;
 select lower(btrim(u.email)),u.email_confirmed_at is not null into v_email,v_verified
 from auth.users u where u.id=auth.uid();
 if not found or not coalesce(v_verified,false) then raise exception 'EMAIL_NOT_VERIFIED'; end if;
 perform 1 from envax.workspace_invitation i where i.id=p_invitation for update;
 select i.* into v_invitation from envax.workspace_invitation i where i.id=p_invitation;
 if not found then raise exception 'INVITATION_NOT_PENDING'; end if;
 perform 1 from envax.workspace w where w.id=v_invitation.workspace_id for update;
 if v_invitation.accepted_at is not null or v_invitation.revoked_at is not null or v_invitation.expires_at<=clock_timestamp() then
  raise exception 'INVITATION_NOT_PENDING';
 end if;
 if extensions.digest(convert_to(p_token,'UTF8'),'sha256') is distinct from v_invitation.token_hash then
  raise exception 'INVALID_INVITATION_TOKEN';
 end if;
 if v_invitation.email_normalized is distinct from v_email then raise exception 'INVITATION_EMAIL_MISMATCH'; end if;
 select w.kind into v_workspace_kind from envax.workspace w where w.id=v_invitation.workspace_id;
 if v_workspace_kind='personal' then raise exception 'PERSONAL_PRIVATE'; end if;
 if exists(select 1 from envax.member m where m.workspace_id=v_invitation.workspace_id and m.user_id=auth.uid() and m.active) then
  raise exception 'ALREADY_MEMBER';
 end if;
 update envax.workspace_invitation i set accepted_at=now(),accepted_by=auth.uid()
 where i.workspace_id=v_invitation.workspace_id and i.id=v_invitation.id;
 insert into envax.member(workspace_id,user_id,role,active)
 values(v_invitation.workspace_id,auth.uid(),v_invitation.role,true)
 on conflict(workspace_id,user_id) do update set role=excluded.role,active=true;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(v_invitation.workspace_id,auth.uid(),'invitation.accepted',v_invitation.id);
 return v_invitation.workspace_id;
end $$;

create function public.envax_change_member_role(p_workspace uuid,p_user uuid,p_role text) returns void
language plpgsql security definer set search_path='' as $$
declare v_actor_role text; v_target_role text; v_kind text;
begin
 if auth.uid() is null or p_user is null then raise exception 'FORBIDDEN'; end if;
 if p_role is null or p_role not in ('admin','cashier','seller','verifier','accountant','collector','announcer') then
  raise exception 'INVALID_ROLE';
 end if;
 v_actor_role:=envax.role_in(p_workspace);
 if v_actor_role is null or v_actor_role not in ('owner','admin') then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 select w.kind into v_kind from envax.workspace w where w.id=p_workspace;
 if not found then raise exception 'FORBIDDEN'; end if;
 if v_kind='personal' then raise exception 'PERSONAL_PRIVATE'; end if;
 v_actor_role:=envax.role_in(p_workspace);
 select m.role into v_target_role from envax.member m
 where m.workspace_id=p_workspace and m.user_id=p_user and m.active for update;
 if not found then raise exception 'MEMBER_NOT_ACTIVE'; end if;
 if v_target_role='owner' then raise exception 'OWNER_IMMUTABLE'; end if;
 if v_actor_role='admin' and (v_target_role='admin' or p_role='admin') then raise exception 'FORBIDDEN'; end if;
 if v_target_role is distinct from p_role then
  update envax.member set role=p_role where workspace_id=p_workspace and user_id=p_user;
  insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
  values(p_workspace,auth.uid(),'member.role_changed',p_user);
 end if;
end $$;

create or replace function public.envax_revoke_member(p_workspace uuid,p_user uuid) returns void
language plpgsql security definer set search_path='' as $$
declare v_actor_role text; v_target_role text; v_kind text;
begin
 if auth.uid() is null or p_user is null then raise exception 'FORBIDDEN'; end if;
 v_actor_role:=envax.role_in(p_workspace);
 if v_actor_role is null or v_actor_role not in ('owner','admin') then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 select w.kind into v_kind from envax.workspace w where w.id=p_workspace;
 if not found then raise exception 'FORBIDDEN'; end if;
 if v_kind='personal' then raise exception 'PERSONAL_PRIVATE'; end if;
 v_actor_role:=envax.role_in(p_workspace);
 select m.role into v_target_role from envax.member m
 where m.workspace_id=p_workspace and m.user_id=p_user and m.active for update;
 if not found then return; end if;
 if v_target_role='owner' then raise exception 'OWNER_IMMUTABLE'; end if;
 if v_actor_role='admin' and v_target_role='admin' then raise exception 'FORBIDDEN'; end if;
 update envax.member set active=false where workspace_id=p_workspace and user_id=p_user and active;
 delete from envax.account_access where workspace_id=p_workspace and user_id=p_user;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'member.revoked',p_user);
end $$;

create function public.envax_revoke_invitation(p_workspace uuid,p_invitation uuid) returns void
language plpgsql security definer set search_path='' as $$
declare v_actor_role text; v_invitation envax.workspace_invitation%rowtype; v_kind text;
begin
 if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;
 v_actor_role:=envax.role_in(p_workspace);
 if v_actor_role is null or v_actor_role not in ('owner','admin') then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 select w.kind into v_kind from envax.workspace w where w.id=p_workspace;
 if not found then raise exception 'FORBIDDEN'; end if;
 if v_kind='personal' then raise exception 'PERSONAL_PRIVATE'; end if;
 v_actor_role:=envax.role_in(p_workspace);
 select i.* into v_invitation from envax.workspace_invitation i
 where i.workspace_id=p_workspace and i.id=p_invitation for update;
 if not found then raise exception 'INVITATION_NOT_FOUND'; end if;
 if v_actor_role='admin' and v_invitation.role='admin' then raise exception 'FORBIDDEN'; end if;
 if v_invitation.accepted_at is not null or v_invitation.revoked_at is not null then return; end if;
 update envax.workspace_invitation set revoked_at=now(),revoked_by=auth.uid()
 where workspace_id=p_workspace and id=p_invitation;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'invitation.revoked',p_invitation);
end $$;

revoke execute on function public.envax_create_invitation(uuid,text,text,interval),
 public.envax_accept_invitation(uuid,text),public.envax_change_member_role(uuid,uuid,text),
 public.envax_revoke_member(uuid,uuid),public.envax_revoke_invitation(uuid,uuid)
 from public,anon,authenticated;
grant execute on function public.envax_create_invitation(uuid,text,text,interval),
 public.envax_accept_invitation(uuid,text),public.envax_change_member_role(uuid,uuid,text),
 public.envax_revoke_member(uuid,uuid),public.envax_revoke_invitation(uuid,uuid)
 to authenticated;
-- The legacy UUID-based add RPC bypasses recipient consent and verified-email redemption.
revoke execute on function public.envax_add_member(uuid,uuid,text) from public,anon,authenticated;

commit;
