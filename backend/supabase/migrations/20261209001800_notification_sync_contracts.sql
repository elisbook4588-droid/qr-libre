-- ENVAX OS P0: authenticated device observations and human-reviewed reconciliation.
-- Notification text is never persisted here. This contract stores parsed facts,
-- provenance and hashes only; it does not confirm a bank movement or create a payment.
begin;

create table envax.authorized_device (
 workspace_id uuid not null references envax.workspace(id),
 id uuid not null default gen_random_uuid(),
 user_id uuid not null references auth.users(id),
 label text not null check(length(trim(label)) between 1 and 120),
 token_hash text not null check(token_hash ~ '^[0-9a-f]{64}$'),
 active boolean not null default true,
 created_at timestamptz not null default clock_timestamp(),
 last_seen_at timestamptz,
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,idempotency_key),
 unique(token_hash)
);
create index authorized_device_by_user on envax.authorized_device(workspace_id,user_id,active);

create table envax.notification_observation (
 workspace_id uuid not null,
 id uuid not null default gen_random_uuid(),
 device_id uuid not null,
 provider text not null check(length(trim(provider)) between 1 and 80),
 source_package text not null check(length(trim(source_package)) between 1 and 200),
 direction text not null check(direction in ('in','out')) default 'in',
 amount_minor bigint check(amount_minor is null or amount_minor>0),
 currency text check(currency is null or currency ~ '^[A-Z]{3}$'),
 reference text check(reference is null or length(reference)<=180),
 observed_at timestamptz not null,
 source_fingerprint text not null check(source_fingerprint ~ '^[0-9a-f]{64}$'),
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default clock_timestamp(),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 foreign key(workspace_id,device_id) references envax.authorized_device(workspace_id,id),
 unique(workspace_id,device_id,idempotency_key),
 unique(workspace_id,device_id,source_fingerprint)
);
create index notification_observation_recent on envax.notification_observation(workspace_id,observed_at desc,id);

create table envax.payment_candidate (
 workspace_id uuid not null,
 id uuid not null default gen_random_uuid(),
 observation_id uuid not null,
 direction text not null check(direction in ('in','out')),
 amount_minor bigint not null check(amount_minor>0),
 currency text not null check(currency ~ '^[A-Z]{3}$'),
 reference text check(reference is null or length(reference)<=180),
 status text not null default 'pending' check(status in ('pending','needs_review','reconciled','rejected')),
 created_at timestamptz not null default clock_timestamp(),
 primary key(workspace_id,id),
 unique(workspace_id,observation_id),
 foreign key(workspace_id,observation_id) references envax.notification_observation(workspace_id,id)
);
create index payment_candidate_status on envax.payment_candidate(workspace_id,status,created_at desc);

create table envax.reconciliation (
 workspace_id uuid not null,
 id uuid not null default gen_random_uuid(),
 candidate_id uuid not null,
 obligation_id uuid not null,
 status text not null default 'needs_review' check(status in ('needs_review','operator_accepted','rejected')),
 match_method text not null check(match_method in ('reference','amount_window','manual')),
 confidence numeric(5,4) not null default 0 check(confidence>=0 and confidence<=1),
 note text,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default clock_timestamp(),
 reviewed_by uuid references auth.users(id),
 reviewed_at timestamptz,
 review_key uuid,
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,candidate_id),
 unique(workspace_id,idempotency_key),
 unique(workspace_id,review_key),
 foreign key(workspace_id,candidate_id) references envax.payment_candidate(workspace_id,id),
 foreign key(workspace_id,obligation_id) references envax.obligation(workspace_id,id)
);

create table envax.evidence (
 workspace_id uuid not null,
 id uuid not null default gen_random_uuid(),
 candidate_id uuid not null,
 reconciliation_id uuid,
 kind text not null check(kind in ('bank_notice','receipt','invoice_a2','invoice_a7','invoice_a8','signature','other')),
 storage_path text not null check(length(trim(storage_path)) between 1 and 500 and storage_path not like 'http://%' and storage_path not like 'https://%'),
 sha256 text not null check(sha256 ~ '^[0-9a-f]{64}$'),
 captured_at timestamptz not null default clock_timestamp(),
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default clock_timestamp(),
 idempotency_key uuid not null,
 request_payload jsonb not null,
 primary key(workspace_id,id),
 unique(workspace_id,idempotency_key),
 foreign key(workspace_id,candidate_id) references envax.payment_candidate(workspace_id,id),
 foreign key(workspace_id,reconciliation_id) references envax.reconciliation(workspace_id,id)
);

alter table envax.authorized_device enable row level security;
alter table envax.notification_observation enable row level security;
alter table envax.payment_candidate enable row level security;
alter table envax.reconciliation enable row level security;
alter table envax.evidence enable row level security;

create policy authorized_device_read on envax.authorized_device for select to authenticated
 using(envax.role_in(workspace_id) in ('owner','admin'));
create policy notification_observation_read on envax.notification_observation for select to authenticated
 using(envax.can_read_operations(workspace_id));
create policy payment_candidate_read on envax.payment_candidate for select to authenticated
 using(envax.can_read_operations(workspace_id));
create policy reconciliation_read on envax.reconciliation for select to authenticated
 using(envax.can_read_operations(workspace_id));
create policy evidence_read on envax.evidence for select to authenticated
 using(envax.can_read_operations(workspace_id));

revoke all on envax.authorized_device,envax.notification_observation,envax.payment_candidate,envax.reconciliation,envax.evidence from public,anon,authenticated;
grant select(workspace_id,id,label,active,created_at,last_seen_at) on envax.authorized_device to authenticated;
grant select(workspace_id,id,device_id,provider,source_package,direction,amount_minor,currency,reference,observed_at,created_by,created_at) on envax.notification_observation to authenticated;
grant select(workspace_id,id,observation_id,direction,amount_minor,currency,reference,status,created_at) on envax.payment_candidate to authenticated;
grant select(workspace_id,id,candidate_id,obligation_id,status,match_method,confidence,note,created_by,created_at,reviewed_by,reviewed_at) on envax.reconciliation to authenticated;
grant select(workspace_id,id,candidate_id,reconciliation_id,kind,storage_path,sha256,captured_at,created_by,created_at) on envax.evidence to authenticated;

create function envax.prevent_reconciliation_identity_mutation() returns trigger
language plpgsql set search_path='' as $$
begin
 if (new.workspace_id,new.candidate_id,new.obligation_id,new.created_by,new.created_at,new.idempotency_key)
  is distinct from (old.workspace_id,old.candidate_id,old.obligation_id,old.created_by,old.created_at,old.idempotency_key) then
  raise exception 'RECONCILIATION_IDENTITY_IMMUTABLE';
 end if;
 return new;
end $$;
create trigger reconciliation_identity_immutable before update on envax.reconciliation
 for each row execute function envax.prevent_reconciliation_identity_mutation();
create function envax.prevent_evidence_mutation() returns trigger
language plpgsql set search_path='' as $$
begin
 raise exception 'EVIDENCE_IMMUTABLE';
end $$;
create trigger evidence_immutable before update or delete on envax.evidence
 for each row execute function envax.prevent_evidence_mutation();

create function public.envax_register_device(p_workspace uuid,p_label text,p_token text,p_key uuid)
returns table(device_id uuid,device_token text)
language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_payload jsonb; v_hash text; v_existing envax.authorized_device%rowtype;
begin
 if auth.uid() is null or p_workspace is null or p_label is null or p_token is null or p_key is null
  or p_token !~ '^[0-9a-f]{64}$' or length(trim(p_label)) not between 1 and 120 then raise exception 'INVALID_DEVICE'; end if;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 v_hash:=encode(extensions.digest(convert_to(p_token,'UTF8'),'sha256'),'hex');
 v_payload:=jsonb_build_object('label',trim(p_label),'token_hash',v_hash);
 select * into v_existing from envax.authorized_device where workspace_id=p_workspace and idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from v_payload or v_existing.user_id is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return query select v_existing.id,p_token; return;
 end if;
 if exists(select 1 from envax.authorized_device where token_hash=v_hash) then raise exception 'DEVICE_TOKEN_EXISTS'; end if;
 insert into envax.authorized_device(workspace_id,user_id,label,token_hash,idempotency_key,request_payload)
 values(p_workspace,auth.uid(),trim(p_label),v_hash,p_key,v_payload) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'device.registered',v_id);
 return query select v_id,p_token;
end $$;

create function public.envax_revoke_device(p_workspace uuid,p_device uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 update envax.authorized_device set active=false where workspace_id=p_workspace and id=p_device and active;
 if found then insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'device.revoked',p_device); end if;
end $$;

create function public.envax_ingest_notification(
 p_device uuid,p_token text,p_provider text,p_source_package text,p_observed_at timestamptz,
 p_amount_minor bigint,p_currency text,p_reference text,p_fingerprint text,p_key uuid,p_direction text default 'in'
) returns table(observation_id uuid,candidate_id uuid)
language plpgsql security definer set search_path='' as $$
declare d envax.authorized_device%rowtype; o envax.notification_observation%rowtype; v_id uuid; v_candidate uuid; v_hash text; payload jsonb;
begin
 if p_device is null or p_token !~ '^[0-9a-f]{64}$' or p_provider is null or p_source_package is null
  or p_observed_at is null or p_fingerprint !~ '^[0-9a-f]{64}$' or p_key is null
  or p_direction not in ('in','out') or (p_amount_minor is not null and p_amount_minor<=0)
  or (p_amount_minor is not null and p_currency is null) then raise exception 'INVALID_NOTIFICATION'; end if;
 v_hash:=encode(extensions.digest(convert_to(p_token,'UTF8'),'sha256'),'hex');
 select * into d from envax.authorized_device where id=p_device and token_hash=v_hash for update;
 if not found then
  if exists(select 1 from envax.authorized_device where id=p_device and not active) then raise exception 'DEVICE_REVOKED'; end if;
  raise exception 'DEVICE_UNAUTHORIZED';
 end if;
 if not d.active then raise exception 'DEVICE_REVOKED'; end if;
 if exists(select 1 from envax.notification_observation where workspace_id=d.workspace_id and device_id=d.id and source_fingerprint=p_fingerprint) then
  select no.id,pc.id into v_id,v_candidate from envax.notification_observation no left join envax.payment_candidate pc on pc.workspace_id=no.workspace_id and pc.observation_id=no.id
   where no.workspace_id=d.workspace_id and no.device_id=d.id and no.source_fingerprint=p_fingerprint;
  return query select v_id,v_candidate; return;
 end if;
 payload:=jsonb_build_object('provider',trim(p_provider),'source_package',trim(p_source_package),'direction',p_direction,'amount_minor',p_amount_minor,'currency',p_currency,'reference',p_reference,'observed_at',p_observed_at,'fingerprint',p_fingerprint);
 select * into o from envax.notification_observation where workspace_id=d.workspace_id and device_id=d.id and idempotency_key=p_key;
 if found then
  if o.request_payload is distinct from payload then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  select pc.id into v_candidate from envax.payment_candidate pc where pc.workspace_id=o.workspace_id and pc.observation_id=o.id;
  return query select o.id,v_candidate; return;
 end if;
 insert into envax.notification_observation(workspace_id,device_id,provider,source_package,direction,amount_minor,currency,reference,observed_at,source_fingerprint,created_by,idempotency_key,request_payload)
 values(d.workspace_id,d.id,trim(p_provider),trim(p_source_package),p_direction,p_amount_minor,p_currency,nullif(trim(p_reference),''),p_observed_at,p_fingerprint,d.user_id,p_key,payload) returning id into v_id;
 if p_amount_minor is not null then
  insert into envax.payment_candidate(workspace_id,observation_id,direction,amount_minor,currency,reference)
  values(d.workspace_id,v_id,p_direction,p_amount_minor,p_currency,nullif(trim(p_reference),'')) returning id into v_candidate;
 end if;
 update envax.authorized_device set last_seen_at=clock_timestamp() where workspace_id=d.workspace_id and id=d.id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(d.workspace_id,d.user_id,'notification.observed',v_id);
 return query select v_id,v_candidate;
end $$;

create function public.envax_list_notification_observations(p_workspace uuid,p_limit integer default 50)
returns table(observation_id uuid,device_id uuid,provider text,source_package text,direction text,amount_minor text,currency text,reference text,observed_at timestamptz,created_at timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 return query select no.id,no.device_id,no.provider,no.source_package,no.direction,no.amount_minor::text,no.currency,no.reference,no.observed_at,no.created_at
 from envax.notification_observation no where no.workspace_id=p_workspace order by no.observed_at desc,no.id limit least(200,greatest(1,coalesce(p_limit,50)));
end $$;

create function public.envax_list_payment_candidates(p_workspace uuid,p_limit integer default 50)
returns table(candidate_id uuid,observation_id uuid,direction text,amount_minor text,currency text,reference text,status text,created_at timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 return query select pc.id,pc.observation_id,pc.direction,pc.amount_minor::text,pc.currency,pc.reference,pc.status,pc.created_at
 from envax.payment_candidate pc where pc.workspace_id=p_workspace order by pc.created_at desc,pc.id limit least(200,greatest(1,coalesce(p_limit,50)));
end $$;

create function public.envax_propose_reconciliation(p_workspace uuid,p_candidate uuid,p_obligation uuid,p_method text,p_key uuid)
returns table(reconciliation_id uuid)
language plpgsql security definer set search_path='' as $$
declare c envax.payment_candidate%rowtype; o envax.obligation%rowtype; op envax.operation%rowtype; v_id uuid; v_existing envax.reconciliation%rowtype; payload jsonb; v_confidence numeric(5,4);
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier'),false) then raise exception 'FORBIDDEN'; end if;
 if p_method not in ('reference','amount_window','manual') or p_key is null then raise exception 'INVALID_RECONCILIATION'; end if;
 select * into c from envax.payment_candidate where workspace_id=p_workspace and id=p_candidate;
 select * into o from envax.obligation where workspace_id=p_workspace and id=p_obligation;
 select * into op from envax.operation where workspace_id=p_workspace and id=o.operation_id;
 if not found or o.currency is distinct from c.currency or o.direction is distinct from (case when c.direction='in' then 'receivable' else 'payable' end) then raise exception 'RECONCILIATION_MISMATCH'; end if;
 payload:=jsonb_build_object('candidate',p_candidate,'obligation',p_obligation,'method',p_method);
 select * into v_existing from envax.reconciliation where workspace_id=p_workspace and idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from payload or v_existing.created_by is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return query select v_existing.id; return;
 end if;
 v_confidence:=case when p_method='reference' and c.reference is not null and c.reference=op.external_ref then 1 else 0.5 end;
 insert into envax.reconciliation(workspace_id,candidate_id,obligation_id,match_method,confidence,created_by,idempotency_key,request_payload)
 values(p_workspace,p_candidate,p_obligation,p_method,v_confidence,auth.uid(),p_key,payload)
 returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'reconciliation.proposed',v_id);
 return query select v_id;
end $$;

create function public.envax_attach_evidence(p_workspace uuid,p_candidate uuid,p_reconciliation uuid,p_kind text,p_storage_path text,p_sha256 text,p_key uuid)
returns table(evidence_id uuid)
language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_existing envax.evidence%rowtype; payload jsonb;
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier','collector'),false) then raise exception 'FORBIDDEN'; end if;
 if p_kind is null or p_storage_path is null or p_sha256 !~ '^[0-9a-f]{64}$' or p_key is null then raise exception 'INVALID_EVIDENCE'; end if;
 if not exists(select 1 from envax.payment_candidate where workspace_id=p_workspace and id=p_candidate) then raise exception 'CANDIDATE_NOT_FOUND'; end if;
 if p_reconciliation is not null and not exists(select 1 from envax.reconciliation where workspace_id=p_workspace and id=p_reconciliation and candidate_id=p_candidate) then raise exception 'RECONCILIATION_NOT_FOUND'; end if;
 payload:=jsonb_build_object('candidate',p_candidate,'reconciliation',p_reconciliation,'kind',p_kind,'storage_path',p_storage_path,'sha256',p_sha256);
 select * into v_existing from envax.evidence where workspace_id=p_workspace and idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from payload or v_existing.created_by is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return query select v_existing.id; return;
 end if;
 insert into envax.evidence(workspace_id,candidate_id,reconciliation_id,kind,storage_path,sha256,created_by,idempotency_key,request_payload)
 values(p_workspace,p_candidate,p_reconciliation,p_kind,p_storage_path,p_sha256,auth.uid(),p_key,payload) returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'evidence.attached',v_id);
 return query select v_id;
end $$;

create function public.envax_review_reconciliation(p_workspace uuid,p_reconciliation uuid,p_status text,p_note text,p_key uuid)
returns void
language plpgsql security definer set search_path='' as $$
declare v_candidate uuid; v_current_status text; v_current_key uuid;
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant'),false) then raise exception 'FORBIDDEN'; end if;
 if p_status not in ('operator_accepted','rejected') or p_key is null then raise exception 'INVALID_RECONCILIATION_REVIEW'; end if;
 select candidate_id,status,review_key into v_candidate,v_current_status,v_current_key from envax.reconciliation where workspace_id=p_workspace and id=p_reconciliation for update;
 if not found then raise exception 'RECONCILIATION_NOT_FOUND'; end if;
 if v_current_status<>'needs_review' then
  if v_current_key=p_key then return; end if;
  raise exception 'RECONCILIATION_ALREADY_REVIEWED';
 end if;
 if p_status='operator_accepted' and not exists(select 1 from envax.evidence where workspace_id=p_workspace and reconciliation_id=p_reconciliation) then raise exception 'EVIDENCE_REQUIRED'; end if;
 update envax.reconciliation set status=p_status,note=nullif(trim(p_note),''),reviewed_by=auth.uid(),reviewed_at=clock_timestamp(),review_key=p_key where workspace_id=p_workspace and id=p_reconciliation;
 update envax.payment_candidate set status=case when p_status='operator_accepted' then 'reconciled' else 'rejected' end where workspace_id=p_workspace and id=v_candidate;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'reconciliation.reviewed',p_reconciliation);
end $$;

create function public.envax_list_reconciliations(p_workspace uuid,p_limit integer default 50)
returns table(reconciliation_id uuid,candidate_id uuid,obligation_id uuid,status text,match_method text,confidence numeric,note text,reviewed_at timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not envax.can_read_operations(p_workspace) then raise exception 'FORBIDDEN'; end if;
 return query select r.id,r.candidate_id,r.obligation_id,r.status,r.match_method,r.confidence,r.note,r.reviewed_at
 from envax.reconciliation r where r.workspace_id=p_workspace order by r.created_at desc,r.id limit least(200,greatest(1,coalesce(p_limit,50)));
end $$;

revoke execute on function public.envax_register_device(uuid,text,text,uuid),public.envax_revoke_device(uuid,uuid),public.envax_ingest_notification(uuid,text,text,text,timestamptz,bigint,text,text,text,uuid,text),public.envax_list_notification_observations(uuid,integer),public.envax_list_payment_candidates(uuid,integer),public.envax_propose_reconciliation(uuid,uuid,uuid,text,uuid),public.envax_attach_evidence(uuid,uuid,uuid,text,text,text,uuid),public.envax_review_reconciliation(uuid,uuid,text,text,uuid),public.envax_list_reconciliations(uuid,integer) from public,anon,authenticated;
grant execute on function public.envax_register_device(uuid,text,text,uuid),public.envax_revoke_device(uuid,uuid),public.envax_ingest_notification(uuid,text,text,text,timestamptz,bigint,text,text,text,uuid,text),public.envax_list_notification_observations(uuid,integer),public.envax_list_payment_candidates(uuid,integer),public.envax_propose_reconciliation(uuid,uuid,uuid,text,uuid),public.envax_attach_evidence(uuid,uuid,uuid,text,text,text,uuid),public.envax_review_reconciliation(uuid,uuid,text,text,uuid),public.envax_list_reconciliations(uuid,integer) to authenticated;
grant execute on function public.envax_ingest_notification(uuid,text,text,text,timestamptz,bigint,text,text,text,uuid,text) to anon;

commit;

