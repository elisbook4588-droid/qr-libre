-- ENVAX Pay migration 13: explicit, immutable opening balances and net subledger balances.
begin;

create table envax.account_opening (
 workspace_id uuid not null,
 id uuid not null default gen_random_uuid(),
 account_id uuid not null,
 amount_minor bigint not null check(amount_minor>=0),
 currency text not null check(currency ~ '^[A-Z]{3}$'),
 effective_at timestamptz not null,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default clock_timestamp(),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,account_id),
 unique(workspace_id,idempotency_key),
 foreign key(workspace_id,account_id) references envax.account(workspace_id,id)
);
create index account_opening_by_account on envax.account_opening(workspace_id,account_id);
alter table envax.account_opening enable row level security;
create policy account_opening_read on envax.account_opening for select to authenticated
 using(envax.can_read_account(workspace_id,account_id));
revoke all on envax.account_opening from public,anon,authenticated;
grant select(workspace_id,id,account_id,amount_minor,currency,effective_at,created_by,created_at)
 on envax.account_opening to authenticated;

create table envax.account_adjustment (
 workspace_id uuid not null,
 id uuid not null default gen_random_uuid(),
 account_id uuid not null,
 delta_minor bigint not null check(delta_minor<>0 and delta_minor<>(-9223372036854775808)::bigint),
 currency text not null check(currency ~ '^[A-Z]{3}$'),
 reason text not null check(length(trim(reason)) between 3 and 240),
 occurred_at timestamptz not null,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default clock_timestamp(),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,idempotency_key),
 foreign key(workspace_id,account_id) references envax.account(workspace_id,id)
);
create index account_adjustment_by_account on envax.account_adjustment(workspace_id,account_id,occurred_at);
alter table envax.account_adjustment enable row level security;
create policy account_adjustment_read on envax.account_adjustment for select to authenticated
 using(envax.can_read_account(workspace_id,account_id));
revoke all on envax.account_adjustment from public,anon,authenticated;
grant select(workspace_id,id,account_id,delta_minor,currency,reason,occurred_at,created_by,created_at)
 on envax.account_adjustment to authenticated;

create function envax.prevent_account_opening_mutation()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 raise exception 'OPENING_BALANCE_IMMUTABLE';
end $$;
create trigger account_opening_is_immutable before update or delete on envax.account_opening
 for each row execute function envax.prevent_account_opening_mutation();
revoke execute on function envax.prevent_account_opening_mutation() from public,anon,authenticated;
create trigger account_adjustment_is_immutable before update or delete on envax.account_adjustment
 for each row execute function envax.prevent_account_opening_mutation();

create or replace view envax.account_posting with (security_invoker=true) as
 select p.workspace_id,p.id as movement_id,'payment'::text as movement_type,
  ('account:'||p.account_id::text) as ledger_account,p.account_id,p.currency,
  case when p.direction='in' then p.amount_minor else 0::bigint end as debit_minor,
  case when p.direction='out' then p.amount_minor else 0::bigint end as credit_minor,p.occurred_at
 from envax.payment p
 union all
 select p.workspace_id,p.id,'payment'::text,'payment_clearing',null::uuid,p.currency,
  case when p.direction='out' then p.amount_minor else 0::bigint end,
  case when p.direction='in' then p.amount_minor else 0::bigint end,p.occurred_at
 from envax.payment p
 union all
 select r.workspace_id,r.id,'payment_reversal'::text,('account:'||p.account_id::text),p.account_id,p.currency,
  case when p.direction='out' then r.amount_minor else 0::bigint end,
  case when p.direction='in' then r.amount_minor else 0::bigint end,r.occurred_at
 from envax.payment_reversal r join envax.payment p on p.workspace_id=r.workspace_id and p.id=r.payment_id
 union all
 select r.workspace_id,r.id,'payment_reversal'::text,'payment_clearing',null::uuid,p.currency,
  case when p.direction='in' then r.amount_minor else 0::bigint end,
  case when p.direction='out' then r.amount_minor else 0::bigint end,r.occurred_at
 from envax.payment_reversal r join envax.payment p on p.workspace_id=r.workspace_id and p.id=r.payment_id
 union all
 select t.workspace_id,t.id,'internal_transfer'::text,
  ('account:'||t.destination_account_id::text),t.destination_account_id,t.currency,t.amount_minor,0::bigint,t.occurred_at
 from envax.internal_transfer t
 union all
 select t.workspace_id,t.id,'internal_transfer'::text,
  ('account:'||t.source_account_id::text),t.source_account_id,t.currency,0::bigint,t.amount_minor,t.occurred_at
 from envax.internal_transfer t
 union all
 select o.workspace_id,o.id,'account_opening'::text,
  ('account:'||o.account_id::text),o.account_id,o.currency,o.amount_minor,0::bigint,o.effective_at
 from envax.account_opening o
 union all
 select o.workspace_id,o.id,'account_opening'::text,'opening_balance_equity',null::uuid,o.currency,
  0::bigint,o.amount_minor,o.effective_at
 from envax.account_opening o
 union all
 select a.workspace_id,a.id,'account_adjustment'::text,('account:'||a.account_id::text),a.account_id,a.currency,
  case when a.delta_minor>0 then a.delta_minor else 0::bigint end,
  case when a.delta_minor<0 then abs(a.delta_minor) else 0::bigint end,a.occurred_at
 from envax.account_adjustment a
 union all
 select a.workspace_id,a.id,'account_adjustment'::text,'balance_adjustment_equity',null::uuid,a.currency,
  case when a.delta_minor<0 then abs(a.delta_minor) else 0::bigint end,
  case when a.delta_minor>0 then a.delta_minor else 0::bigint end,a.occurred_at
 from envax.account_adjustment a;

create function public.envax_record_opening_balance(
 p_workspace uuid,p_account uuid,p_amount bigint,p_currency text,p_effective_at timestamptz,p_key uuid
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_existing envax.account_opening%rowtype; v_payload jsonb; v_currency text; v_active boolean;
begin
 if auth.uid() is null or p_workspace is null or p_account is null or p_amount is null or p_amount<0
  or p_currency is null or p_currency !~ '^[A-Z]{3}$' or p_effective_at is null or p_effective_at>clock_timestamp()
  or p_key is null then raise exception 'INVALID_OPENING_BALANCE'; end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 select a.currency,a.active into v_currency,v_active from envax.account a
 where a.workspace_id=p_workspace and a.id=p_account;
 if not found or not v_active or v_currency is distinct from p_currency then raise exception 'ACCOUNT_OR_CURRENCY_MISMATCH'; end if;
 v_payload:=jsonb_build_object('account_id',p_account,'amount_minor',p_amount,'currency',p_currency,
  'effective_at',extract(epoch from p_effective_at));
 select * into v_existing from envax.account_opening o where o.workspace_id=p_workspace and o.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload or v_existing.created_by is distinct from auth.uid() then
   raise exception 'IDEMPOTENCY_CONFLICT';
  end if;
  return v_existing.id;
 end if;
 if exists(select 1 from envax.account_opening o where o.workspace_id=p_workspace and o.account_id=p_account) then
  raise exception 'OPENING_BALANCE_EXISTS';
 end if;
 if exists(select 1 from envax.account_posting p where p.workspace_id=p_workspace and p.account_id=p_account
  and p.occurred_at<p_effective_at) then raise exception 'OPENING_AFTER_ACTIVITY'; end if;
 insert into envax.account_opening(workspace_id,account_id,amount_minor,currency,effective_at,created_by,idempotency_key,request_payload)
 values(p_workspace,p_account,p_amount,p_currency,p_effective_at,auth.uid(),p_key,v_payload) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'account.opening_balance_recorded',v_id);
 return v_id;
end $$;

create function public.envax_record_account_adjustment(
 p_workspace uuid,p_account uuid,p_delta bigint,p_reason text,p_occurred_at timestamptz,p_key uuid
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_existing envax.account_adjustment%rowtype; v_payload jsonb;
 v_currency text; v_active boolean; v_opened_at timestamptz;
begin
 if auth.uid() is null or p_workspace is null or p_account is null or p_delta is null or p_delta=0
  or p_delta=(-9223372036854775808)::bigint or p_reason is null or length(trim(p_reason)) not between 3 and 240
  or p_occurred_at is null or p_occurred_at>clock_timestamp() or p_key is null then raise exception 'INVALID_ACCOUNT_ADJUSTMENT'; end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace w where w.id=p_workspace for update;
 if not found or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 select a.currency,a.active,o.effective_at into v_currency,v_active,v_opened_at
 from envax.account a left join envax.account_opening o on o.workspace_id=a.workspace_id and o.account_id=a.id
 where a.workspace_id=p_workspace and a.id=p_account;
 if not found or not v_active or v_currency is null then raise exception 'ACCOUNT_OR_CURRENCY_MISMATCH'; end if;
 if v_opened_at is null then raise exception 'OPENING_BALANCE_REQUIRED'; end if;
 if p_occurred_at<v_opened_at then raise exception 'ADJUSTMENT_BEFORE_OPENING'; end if;
 v_payload:=jsonb_build_object('account_id',p_account,'delta_minor',p_delta,'reason',trim(p_reason),
  'occurred_at',extract(epoch from p_occurred_at),'currency',v_currency);
 select * into v_existing from envax.account_adjustment a where a.workspace_id=p_workspace and a.idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload or v_existing.created_by is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return v_existing.id;
 end if;
 insert into envax.account_adjustment(workspace_id,account_id,delta_minor,currency,reason,occurred_at,created_by,idempotency_key,request_payload)
 values(p_workspace,p_account,p_delta,v_currency,trim(p_reason),p_occurred_at,auth.uid(),p_key,v_payload) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'account.balance_adjusted',v_id);
 return v_id;
end $$;

create function public.envax_list_account_balances(p_workspace uuid)
returns table(account_id uuid,label text,kind text,currency text,initialized boolean,
 opening_minor bigint,balance_minor numeric,as_of timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or envax.role_in(p_workspace) is null then raise exception 'FORBIDDEN'; end if;
 return query
 select a.id,a.label,a.kind,a.currency,(o.id is not null),o.amount_minor,
  case when o.id is null then null::numeric else coalesce(b.net_minor,0) end,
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

revoke execute on function public.envax_record_opening_balance(uuid,uuid,bigint,text,timestamptz,uuid),
 public.envax_record_account_adjustment(uuid,uuid,bigint,text,timestamptz,uuid),
 public.envax_list_account_balances(uuid) from public,anon,authenticated;
grant execute on function public.envax_record_opening_balance(uuid,uuid,bigint,text,timestamptz,uuid),
 public.envax_record_account_adjustment(uuid,uuid,bigint,text,timestamptz,uuid),
 public.envax_list_account_balances(uuid) to authenticated;

commit;
