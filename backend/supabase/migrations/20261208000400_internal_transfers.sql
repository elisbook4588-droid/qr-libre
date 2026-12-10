-- ENVAX Pay migration 4: immutable, atomic transfers between owned accounts.
begin;
create table envax.internal_transfer (
 workspace_id uuid not null,
 id uuid not null default gen_random_uuid(),
 source_account_id uuid not null,
 destination_account_id uuid not null,
 amount_minor bigint not null check(amount_minor>0),
 currency text not null check(currency ~ '^[A-Z]{3}$'),
 occurred_at timestamptz not null,
 created_at timestamptz not null default now(),
 created_by uuid not null references auth.users(id),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,idempotency_key),
 check(source_account_id<>destination_account_id),
 foreign key(workspace_id,source_account_id) references envax.account(workspace_id,id),
 foreign key(workspace_id,destination_account_id) references envax.account(workspace_id,id)
);
create index internal_transfer_by_time on envax.internal_transfer(workspace_id,occurred_at desc,id desc);
alter table envax.internal_transfer enable row level security;
create policy internal_transfer_read on envax.internal_transfer for select to authenticated
 using(envax.can_read_account(workspace_id,source_account_id) and envax.can_read_account(workspace_id,destination_account_id));
-- Never expose the stored retry payload through PostgREST.
grant select(workspace_id,id,source_account_id,destination_account_id,amount_minor,currency,occurred_at,created_at,created_by,idempotency_key)
 on envax.internal_transfer to authenticated;

-- Canonical movement subledger: transfers debit destination and credit source;
-- they never create a customer/supplier payment or an income/expense record.
create view envax.account_posting with (security_invoker=true) as
 select p.workspace_id,p.id as movement_id,'payment'::text as movement_type,
  ('account:'||p.account_id::text) as ledger_account,p.account_id,p.currency,
  case when p.direction='in' then p.amount_minor else 0::bigint end as debit_minor,
  case when p.direction='out' then p.amount_minor else 0::bigint end as credit_minor,
  p.occurred_at
 from envax.payment p
 union all
 select p.workspace_id,p.id,'payment'::text,'payment_clearing',null::uuid,p.currency,
  case when p.direction='out' then p.amount_minor else 0::bigint end,
  case when p.direction='in' then p.amount_minor else 0::bigint end,
  p.occurred_at
 from envax.payment p
 union all
 select t.workspace_id,t.id,'internal_transfer'::text,
  ('account:'||t.destination_account_id::text),t.destination_account_id,t.currency,
  t.amount_minor,0::bigint,t.occurred_at
 from envax.internal_transfer t
 union all
 select t.workspace_id,t.id,'internal_transfer'::text,
  ('account:'||t.source_account_id::text),t.source_account_id,t.currency,
  0::bigint,t.amount_minor,t.occurred_at
 from envax.internal_transfer t;
grant select on envax.account_posting to authenticated;

create function public.envax_record_internal_transfer(
 p_workspace uuid,p_source_account uuid,p_destination_account uuid,
 p_amount bigint,p_currency text,p_occurred timestamptz,p_key uuid
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 v_id uuid; v_payload jsonb; v_existing jsonb; v_actor uuid;
 v_source_currency text; v_source_kind text; v_source_active boolean;
 v_destination_currency text; v_destination_kind text; v_destination_active boolean;
begin
 if auth.uid() is null or p_workspace is null or p_source_account is null or p_destination_account is null
  or p_amount is null or p_amount<=0 or p_currency is null or p_currency !~ '^[A-Z]{3}$'
  or p_occurred is null or p_key is null then raise exception 'INVALID_TRANSFER'; end if;
 if p_source_account=p_destination_account then raise exception 'INVALID_TRANSFER_ACCOUNTS'; end if;
 if not coalesce(envax.can_record_account(p_workspace,p_source_account),false)
  or not coalesce(envax.can_record_account(p_workspace,p_destination_account),false) then raise exception 'FORBIDDEN'; end if;

 -- Serialize all writes for one workspace so transfers and payment writes cannot race
 -- when the account/permission state is checked and the event is inserted.
 perform 1 from envax.workspace where id=p_workspace for update;
 if not found then raise exception 'FORBIDDEN'; end if;
 if not coalesce(envax.can_record_account(p_workspace,p_source_account),false)
  or not coalesce(envax.can_record_account(p_workspace,p_destination_account),false) then raise exception 'FORBIDDEN'; end if;

 select currency,kind,active into v_source_currency,v_source_kind,v_source_active
 from envax.account where workspace_id=p_workspace and id=p_source_account;
 if not found or not v_source_active then raise exception 'ACCOUNT_OR_CURRENCY_MISMATCH'; end if;
 select currency,kind,active into v_destination_currency,v_destination_kind,v_destination_active
 from envax.account where workspace_id=p_workspace and id=p_destination_account;
 if not found or not v_destination_active then raise exception 'ACCOUNT_OR_CURRENCY_MISMATCH'; end if;
 if v_source_currency is distinct from p_currency or v_destination_currency is distinct from p_currency
  or v_source_currency is distinct from v_destination_currency then raise exception 'ACCOUNT_OR_CURRENCY_MISMATCH'; end if;
 if v_source_kind='card_clearing' or v_destination_kind='card_clearing' then raise exception 'INVALID_TRANSFER_ACCOUNTS'; end if;

 v_payload:=jsonb_build_object(
  'source_account',p_source_account,'destination_account',p_destination_account,
  'amount_minor',p_amount,'currency',p_currency,'occurred',extract(epoch from p_occurred)
 );
 select id,request_payload,created_by into v_id,v_existing,v_actor
 from envax.internal_transfer where workspace_id=p_workspace and idempotency_key=p_key;
 if found then
  if v_existing is distinct from v_payload or v_actor is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return v_id;
 end if;

 insert into envax.internal_transfer(workspace_id,source_account_id,destination_account_id,amount_minor,currency,occurred_at,created_by,idempotency_key,request_payload)
 values(p_workspace,p_source_account,p_destination_account,p_amount,p_currency,p_occurred,auth.uid(),p_key,v_payload)
 returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id)
 values(p_workspace,auth.uid(),'internal_transfer.recorded',v_id);
 return v_id;
end $$;

create function public.envax_list_account_postings(p_workspace uuid,p_limit int default 100)
returns table(movement_id uuid,movement_type text,ledger_account text,account_id uuid,currency text,debit_minor bigint,credit_minor bigint,occurred_at timestamptz)
language sql stable security invoker set search_path='' as $$
 select p.movement_id,p.movement_type,p.ledger_account,p.account_id,p.currency,p.debit_minor,p.credit_minor,p.occurred_at
 from envax.account_posting p
 where p.workspace_id=p_workspace
 order by p.occurred_at desc,p.movement_id,p.ledger_account
 limit least(500,greatest(1,coalesce(p_limit,100)))
$$;

revoke execute on function public.envax_record_internal_transfer(uuid,uuid,uuid,bigint,text,timestamptz,uuid),
 public.envax_list_account_postings(uuid,int) from public,anon,authenticated;
grant execute on function public.envax_record_internal_transfer(uuid,uuid,uuid,bigint,text,timestamptz,uuid),
 public.envax_list_account_postings(uuid,int) to authenticated;
commit;
