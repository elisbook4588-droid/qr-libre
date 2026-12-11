-- ENVAX Pay: strengthen observation and reconciliation retries. No bank confirmation or ledger posting.
begin;
-- Upgrade compatibility for environments where the evidence column was added separately.
alter table envax.evidence add column if not exists request_payload jsonb;
-- Existing metadata may lack a reconstructible original request; legacy retries fail closed.
create or replace function public.envax_ingest_notification(
 p_device uuid,p_token text,p_provider text,p_source_package text,p_observed_at timestamptz,
 p_amount_minor bigint,p_currency text,p_reference text,p_fingerprint text,p_key uuid,p_direction text default 'in'
) returns table(observation_id uuid,candidate_id uuid)
language plpgsql security definer set search_path='' as $$
declare d envax.authorized_device%rowtype; o envax.notification_observation%rowtype; v_id uuid; v_candidate uuid; v_hash text; payload jsonb;
begin
 if p_device is null or p_token is null or p_token !~ '^[0-9a-f]{64}$' or p_provider is null or p_source_package is null
  or p_observed_at is null or p_fingerprint is null or p_fingerprint !~ '^[0-9a-f]{64}$' or p_key is null
  or p_direction is null or p_direction not in ('in','out') or (p_amount_minor is not null and p_amount_minor<=0)
  or (p_amount_minor is not null and p_currency is null) then raise exception 'INVALID_NOTIFICATION'; end if;
 v_hash:=encode(extensions.digest(convert_to(p_token,'UTF8'),'sha256'),'hex');
 select * into d from envax.authorized_device where id=p_device and token_hash=v_hash for update;
 if not found then
  raise exception 'DEVICE_UNAUTHORIZED';
 end if;
 if not d.active or not exists(select 1 from envax.member m where m.workspace_id=d.workspace_id and m.user_id=d.user_id and m.active and m.role in ('owner','admin')) then
  raise exception 'DEVICE_REVOKED';
 end if;
 payload:=jsonb_build_object('provider',trim(p_provider),'source_package',trim(p_source_package),'direction',p_direction,'amount_minor',p_amount_minor,'currency',p_currency,'reference',p_reference,'observed_at',p_observed_at,'fingerprint',p_fingerprint);
 select * into o from envax.notification_observation where workspace_id=d.workspace_id and device_id=d.id and idempotency_key=p_key;
 if found then
  if o.request_payload is distinct from payload then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  select pc.id into v_candidate from envax.payment_candidate pc where pc.workspace_id=o.workspace_id and pc.observation_id=o.id;
  return query select o.id,v_candidate; return;
 end if;
 -- Fingerprint retries may use another request UUID, but never different facts.
 select * into o from envax.notification_observation where workspace_id=d.workspace_id and device_id=d.id and source_fingerprint=p_fingerprint;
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

create or replace function public.envax_propose_reconciliation(p_workspace uuid,p_candidate uuid,p_obligation uuid,p_method text,p_key uuid)
returns table(reconciliation_id uuid)
language plpgsql security definer set search_path='' as $$
declare c envax.payment_candidate%rowtype; o envax.obligation%rowtype; op envax.operation%rowtype; v_id uuid; v_existing envax.reconciliation%rowtype; payload jsonb; v_confidence numeric(5,4);
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier'),false) then raise exception 'FORBIDDEN'; end if;
 if p_method is null or p_method not in ('reference','amount_window','manual') or p_key is null then raise exception 'INVALID_RECONCILIATION'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier'),false) then raise exception 'FORBIDDEN'; end if;
 select * into c from envax.payment_candidate where workspace_id=p_workspace and id=p_candidate;
 if not found then raise exception 'CANDIDATE_NOT_FOUND'; end if;
 select * into o from envax.obligation where workspace_id=p_workspace and id=p_obligation;
 if not found then raise exception 'OBLIGATION_NOT_FOUND'; end if;
 select * into op from envax.operation where workspace_id=p_workspace and id=o.operation_id;
 if not found or o.currency is distinct from c.currency or o.direction is distinct from (case when c.direction='in' then 'receivable' else 'payable' end) then raise exception 'RECONCILIATION_MISMATCH'; end if;
 payload:=jsonb_build_object('candidate',p_candidate,'obligation',p_obligation,'method',p_method);
 select * into v_existing from envax.reconciliation where workspace_id=p_workspace and idempotency_key=p_key;
 if found then
  if v_existing.request_payload is distinct from payload or v_existing.created_by is distinct from auth.uid() then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return query select v_existing.id; return;
 end if;
 if c.status not in ('pending','needs_review') then raise exception 'CANDIDATE_ALREADY_REVIEWED'; end if;
 if exists(select 1 from envax.reconciliation r where r.workspace_id=p_workspace and r.candidate_id=p_candidate) then raise exception 'CANDIDATE_ALREADY_PROPOSED'; end if;
 v_confidence:=case when p_method='reference' and c.reference is not null and c.reference=op.external_ref and c.amount_minor=o.amount_minor then 1 else 0.5 end;
 insert into envax.reconciliation(workspace_id,candidate_id,obligation_id,match_method,confidence,created_by,idempotency_key,request_payload)
 values(p_workspace,p_candidate,p_obligation,p_method,v_confidence,auth.uid(),p_key,payload)
 returning id into v_id;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'reconciliation.proposed',v_id);
 return query select v_id;
end $$;

create or replace function public.envax_attach_evidence(p_workspace uuid,p_candidate uuid,p_reconciliation uuid,p_kind text,p_storage_path text,p_sha256 text,p_key uuid)
returns table(evidence_id uuid)
language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_existing envax.evidence%rowtype; payload jsonb;
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier','collector'),false) then raise exception 'FORBIDDEN'; end if;
 if p_kind is null or p_storage_path is null or p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' or p_key is null then raise exception 'INVALID_EVIDENCE'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier','collector'),false) then raise exception 'FORBIDDEN'; end if;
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

create or replace function public.envax_review_reconciliation(p_workspace uuid,p_reconciliation uuid,p_status text,p_note text,p_key uuid)
returns void
language plpgsql security definer set search_path='' as $$
declare v_candidate uuid; v_current_status text; v_current_key uuid; v_actor uuid; v_note text;
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant'),false) then raise exception 'FORBIDDEN'; end if;
 if p_status is null or p_status not in ('operator_accepted','rejected') or p_key is null then raise exception 'INVALID_RECONCILIATION_REVIEW'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant'),false) then raise exception 'FORBIDDEN'; end if;
 select candidate_id,status,review_key,reviewed_by,note into v_candidate,v_current_status,v_current_key,v_actor,v_note from envax.reconciliation where workspace_id=p_workspace and id=p_reconciliation for update;
 if not found then raise exception 'RECONCILIATION_NOT_FOUND'; end if;
 if v_current_status<>'needs_review' then
  if v_current_key=p_key then
   if v_actor is distinct from auth.uid() or v_current_status is distinct from p_status or v_note is distinct from nullif(trim(p_note),'') then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
   return;
  end if;
  raise exception 'RECONCILIATION_ALREADY_REVIEWED';
 end if;
 if p_status='operator_accepted' and not exists(select 1 from envax.evidence where workspace_id=p_workspace and reconciliation_id=p_reconciliation) then raise exception 'EVIDENCE_REQUIRED'; end if;
 update envax.reconciliation set status=p_status,note=nullif(trim(p_note),''),reviewed_by=auth.uid(),reviewed_at=clock_timestamp(),review_key=p_key where workspace_id=p_workspace and id=p_reconciliation;
 update envax.payment_candidate set status=case when p_status='operator_accepted' then 'reconciled' else 'rejected' end where workspace_id=p_workspace and id=v_candidate;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'reconciliation.reviewed',p_reconciliation);
end $$;
commit;

