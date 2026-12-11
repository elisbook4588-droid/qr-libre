-- Disposable local Supabase database only. Never use production data.
-- Contract seam: device token -> observation -> candidate -> evidence -> reconciliation.
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.cashier', :'cashier_id', true);
select set_config('test.outsider', :'outsider_id', true);
set local role authenticated;

do $$
declare
 w uuid; account_id uuid; obligation_id uuid; device_id uuid; retry_device uuid;
 observation_id uuid; retry_observation uuid; v_candidate_id uuid; v_reconciliation_id uuid;
 evidence_id uuid; token text:=repeat('a',64); request_key uuid:=gen_random_uuid();
 review_key uuid:=gen_random_uuid(); blocked boolean; before_payments bigint; before_obligations bigint; status text; amount text;
begin
 w:=public.envax_create_workspace('Notification sync smoke','business');
 account_id:=public.envax_create_account(w,'Sync bank','bank');
 obligation_id:=public.envax_create_obligation(w,'sale','credit','receivable',500000,'COP',current_date+5,'SYNC-001',gen_random_uuid());
 select count(*) into before_payments from envax.payment where workspace_id=w;
 select count(*) into before_obligations from envax.obligation where workspace_id=w;

 select d.device_id into device_id from public.envax_register_device(w,'Android test',token,request_key) d;
 select d.device_id into retry_device from public.envax_register_device(w,'Android test',token,request_key) d;
 if device_id is null or retry_device<>device_id then raise exception 'DEVICE_IDEMPOTENCY_FAILED'; end if;

 select o.observation_id,o.candidate_id into observation_id,v_candidate_id
 from public.envax_ingest_notification(device_id,token,'nequi','com.nequi.MobileApp',
  '2026-12-09T12:00:00Z',500000,'COP','SYNC-001',repeat('b',64),gen_random_uuid()) o;
 select o.observation_id,o.candidate_id into retry_observation,v_candidate_id
 from public.envax_ingest_notification(device_id,token,'nequi','com.nequi.MobileApp',
  '2026-12-09T12:00:00Z',500000,'COP','SYNC-001',repeat('b',64),gen_random_uuid()) o;
 if observation_id is null or retry_observation<>observation_id then raise exception 'OBSERVATION_FINGERPRINT_DEDUPE_FAILED'; end if;
 if v_candidate_id is null then raise exception 'PAYMENT_CANDIDATE_NOT_CREATED'; end if;
 blocked:=false;
 begin
  perform public.envax_ingest_notification(device_id,token,'nequi','com.nequi.MobileApp',
   '2026-12-09T12:00:00Z',999999,'COP','SYNC-001',repeat('b',64),gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'FINGERPRINT_CHANGED_PAYLOAD_ALLOWED'; end if;
 if (select count(*) from envax.payment where workspace_id=w)<>before_payments
  or (select count(*) from envax.obligation where workspace_id=w)<>before_obligations then
  raise exception 'OBSERVATION_CREATED_FINANCIAL_RECORD';
 end if;

  select r.reconciliation_id into v_reconciliation_id
 from public.envax_propose_reconciliation(w,v_candidate_id,obligation_id,'reference',gen_random_uuid()) r;
  if v_reconciliation_id is null then raise exception 'RECONCILIATION_NOT_PROPOSED'; end if;
  select r.status into status from public.envax_list_reconciliations(w,50) r where r.reconciliation_id=v_reconciliation_id;
 if status is distinct from 'needs_review' then raise exception 'RECONCILIATION_AUTO_ACCEPTED'; end if;
  if (select confidence from public.envax_list_reconciliations(w,50) r where r.reconciliation_id=v_reconciliation_id)<>1 then raise exception 'REFERENCE_MATCH_CONFIDENCE_FAILED'; end if;

 select e.evidence_id into evidence_id
  from public.envax_attach_evidence(w,v_candidate_id,v_reconciliation_id,'invoice_a2','private/sync-001.jpg',repeat('c',64),gen_random_uuid()) e;
 if evidence_id is null then raise exception 'EVIDENCE_NOT_ATTACHED'; end if;
  perform public.envax_review_reconciliation(w,v_reconciliation_id,'operator_accepted','operator reviewed',review_key);
  perform public.envax_review_reconciliation(w,v_reconciliation_id,'operator_accepted','operator reviewed',review_key);
 blocked:=false;
 begin
   perform public.envax_review_reconciliation(w,v_reconciliation_id,'rejected','changed decision',review_key);
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'REVIEW_CHANGED_PAYLOAD_ALLOWED'; end if;
  select r.status into status from public.envax_list_reconciliations(w,50) r where r.reconciliation_id=v_reconciliation_id;
 if status is distinct from 'operator_accepted' then raise exception 'RECONCILIATION_REVIEW_FAILED'; end if;
 if (select c.status from public.envax_list_payment_candidates(w,50) c where c.candidate_id=v_candidate_id) is distinct from 'reconciled' then raise exception 'CANDIDATE_STATUS_FAILED'; end if;
 if (select count(*) from envax.payment where workspace_id=w)<>before_payments then raise exception 'RECONCILIATION_CREATED_PAYMENT'; end if;

 -- A device token cannot cross workspaces or be used after revocation.
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_revoke_device(w,device_id);
 blocked:=false;
 begin
  perform public.envax_ingest_notification(device_id,token,'nequi','com.nequi.MobileApp',now(),1,'COP','REF-REVOKED',repeat('d',64),gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'DEVICE_REVOKED' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'REVOKED_DEVICE_INGEST_ALLOWED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 blocked:=false;
 begin perform public.envax_list_reconciliations(w,50); exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OUTSIDER_RECONCILIATION_READ_ALLOWED'; end if;
end $$;

rollback;

