-- ENVAX Pay: Supabase PostgreSQL, migration 1. No production credentials.
begin;
create schema if not exists envax;
revoke all on schema envax from public, anon, authenticated;
grant usage on schema envax to authenticated;
create table envax.workspace (
 id uuid primary key default gen_random_uuid(), name text not null check(length(trim(name)) between 1 and 120),
 kind text not null check(kind in ('personal','business','family')),
 created_by uuid not null references auth.users(id), created_at timestamptz not null default now()
);
create table envax.member (
 workspace_id uuid not null references envax.workspace(id), user_id uuid not null references auth.users(id),
 role text not null check(role in ('owner','admin','cashier','seller','verifier','accountant','collector','announcer')),
 active boolean not null default true, primary key(workspace_id,user_id)
);
create table envax.account (
 workspace_id uuid not null references envax.workspace(id), id uuid not null default gen_random_uuid(),
 label text not null check(length(trim(label)) between 1 and 120),
 kind text not null check(kind in ('cash','bank','wallet','card_clearing','other')),
 currency text not null default 'COP' check(currency ~ '^[A-Z]{3}$'),
 active boolean not null default true, primary key(workspace_id,id)
);
create table envax.account_access (
 workspace_id uuid not null, account_id uuid not null, user_id uuid not null,
 can_record boolean not null default false, primary key(workspace_id,account_id,user_id),
 foreign key(workspace_id,account_id) references envax.account(workspace_id,id),
 foreign key(workspace_id,user_id) references envax.member(workspace_id,user_id)
);
create table envax.counterparty (
 workspace_id uuid not null references envax.workspace(id), id uuid not null default gen_random_uuid(),
 name text not null check(length(trim(name)) between 1 and 180),
 kind text not null check(kind in ('customer','supplier','employee','courier','personal','other')),
 primary key(workspace_id,id)
);
create table envax.operation (
 workspace_id uuid not null references envax.workspace(id), id uuid not null default gen_random_uuid(),
 kind text not null check(kind in ('sale','purchase','expense','service','refund','loan','other')),
 condition text not null check(condition in ('cash','credit','prepaid')),
 external_ref text, counterparty_id uuid,
 created_by uuid not null references auth.users(id), created_at timestamptz not null default now(),
 primary key(workspace_id,id),
 foreign key(workspace_id,counterparty_id) references envax.counterparty(workspace_id,id)
);
create table envax.obligation (
 workspace_id uuid not null, id uuid not null default gen_random_uuid(), operation_id uuid not null,
 direction text not null check(direction in ('receivable','payable')),
 amount_minor bigint not null check(amount_minor>0),
 currency text not null check(currency ~ '^[A-Z]{3}$'), due_date date,
 primary key(workspace_id,id),
 foreign key(workspace_id,operation_id) references envax.operation(workspace_id,id)
);
create table envax.audit_event (
 id bigint generated always as identity primary key, workspace_id uuid not null references envax.workspace(id),
 actor_id uuid not null references auth.users(id), action text not null, entity_id uuid not null,
 created_at timestamptz not null default now()
);
create function envax.role_in(p_workspace uuid) returns text
language sql stable security definer set search_path='' as $$
 select m.role from envax.member m where m.workspace_id=p_workspace and m.user_id=auth.uid() and m.active
$$;
create function envax.can_read_account(p_workspace uuid,p_account uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) or
 (envax.role_in(p_workspace) is not null and exists(select 1 from envax.account_access a where a.workspace_id=p_workspace and a.account_id=p_account and a.user_id=auth.uid()))
$$;
create function envax.can_record_account(p_workspace uuid,p_account uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) or
 (envax.role_in(p_workspace) in ('cashier','collector') and exists(select 1 from envax.account_access a where a.workspace_id=p_workspace and a.account_id=p_account and a.user_id=auth.uid() and a.can_record))
$$;
create function envax.can_read_operations(p_workspace uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier','seller','collector'),false)
$$;
alter table envax.workspace enable row level security;
alter table envax.member enable row level security;
alter table envax.account enable row level security;
alter table envax.account_access enable row level security;
alter table envax.counterparty enable row level security;
alter table envax.operation enable row level security;
alter table envax.obligation enable row level security;
alter table envax.audit_event enable row level security;
create policy workspace_read on envax.workspace for select to authenticated using(envax.role_in(id) is not null);
create policy member_read on envax.member for select to authenticated using(user_id=auth.uid() or envax.role_in(workspace_id) in ('owner','admin'));
create policy account_read on envax.account for select to authenticated using(envax.can_read_account(workspace_id,id));
create policy access_read on envax.account_access for select to authenticated using(envax.role_in(workspace_id) in ('owner','admin') or (user_id=auth.uid() and envax.role_in(workspace_id) is not null));
create policy party_read on envax.counterparty for select to authenticated using(envax.can_read_operations(workspace_id));
create policy operation_read on envax.operation for select to authenticated using(envax.can_read_operations(workspace_id));
create policy obligation_read on envax.obligation for select to authenticated using(envax.can_read_operations(workspace_id));
create policy audit_read on envax.audit_event for select to authenticated using(envax.role_in(workspace_id) in ('owner','admin'));
grant select on all tables in schema envax to authenticated;
-- RPCs are in public for default PostgREST exposure; data remains in private schema.
create function public.envax_create_workspace(p_name text,p_kind text) returns uuid
language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;
 insert into envax.workspace(name,kind,created_by) values(trim(p_name),p_kind,auth.uid()) returning id into v_id;
 insert into envax.member(workspace_id,user_id,role) values(v_id,auth.uid(),'owner');
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(v_id,auth.uid(),'workspace.created',v_id);
 return v_id;
end $$;
-- Membership only for existing authenticated users. Consent/invitations and revocation UI are next.
create function public.envax_add_member(p_workspace uuid,p_user uuid,p_role text) returns void
language plpgsql security definer set search_path='' as $$
begin
 if envax.role_in(p_workspace) is distinct from 'owner' then raise exception 'FORBIDDEN'; end if;
 if p_role is null or p_role='owner' then raise exception 'INVALID_ROLE'; end if;
 if exists(select 1 from envax.workspace where id=p_workspace and kind='personal') then raise exception 'PERSONAL_PRIVATE'; end if;
 insert into envax.member(workspace_id,user_id,role) values(p_workspace,p_user,p_role);
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'member.added',p_user);
end $$;
create function public.envax_create_account(p_workspace uuid,p_label text,p_kind text,p_currency text default 'COP') returns uuid
language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 insert into envax.account(workspace_id,label,kind,currency) values(p_workspace,trim(p_label),p_kind,p_currency) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'account.created',v_id);
 return v_id;
end $$;
create function public.envax_grant_account(p_workspace uuid,p_account uuid,p_user uuid,p_record boolean) returns void
language plpgsql security definer set search_path='' as $$
begin
 if envax.role_in(p_workspace) is distinct from 'owner' then raise exception 'FORBIDDEN'; end if;
 if not exists(select 1 from envax.member where workspace_id=p_workspace and user_id=p_user and active) then raise exception 'MEMBER_NOT_ACTIVE'; end if;
 insert into envax.account_access(workspace_id,account_id,user_id,can_record) values(p_workspace,p_account,p_user,p_record)
 on conflict(workspace_id,account_id,user_id) do update set can_record=excluded.can_record;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'account.access_changed',p_account);
end $$;
create function public.envax_create_obligation(p_workspace uuid,p_kind text,p_condition text,p_direction text,p_amount bigint,p_currency text,p_due date,p_reference text default null) returns uuid
language plpgsql security definer set search_path='' as $$
declare v_operation uuid; v_obligation uuid;
begin
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','cashier','seller'),false) then raise exception 'FORBIDDEN'; end if;
 if (p_kind='sale' and p_direction is distinct from 'receivable') or (p_kind in ('purchase','expense') and p_direction is distinct from 'payable') then raise exception 'DIRECTION_MISMATCH'; end if;
 insert into envax.operation(workspace_id,kind,condition,external_ref,created_by) values(p_workspace,p_kind,p_condition,p_reference,auth.uid()) returning id into v_operation;
 insert into envax.obligation(workspace_id,operation_id,direction,amount_minor,currency,due_date) values(p_workspace,v_operation,p_direction,p_amount,p_currency,p_due) returning id into v_obligation;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'obligation.created',v_obligation);
 return v_obligation;
end $$;
revoke execute on all functions in schema envax from public,anon,authenticated;
grant execute on function envax.role_in(uuid),envax.can_read_account(uuid,uuid),envax.can_record_account(uuid,uuid),envax.can_read_operations(uuid) to authenticated;
revoke execute on function public.envax_create_workspace(text,text),public.envax_add_member(uuid,uuid,text),public.envax_create_account(uuid,text,text,text),public.envax_grant_account(uuid,uuid,uuid,boolean),public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text) from public,anon,authenticated;
grant execute on function public.envax_create_workspace(text,text),public.envax_add_member(uuid,uuid,text),public.envax_create_account(uuid,text,text,text),public.envax_grant_account(uuid,uuid,uuid,boolean),public.envax_create_obligation(uuid,text,text,text,bigint,text,date,text) to authenticated;
commit;
