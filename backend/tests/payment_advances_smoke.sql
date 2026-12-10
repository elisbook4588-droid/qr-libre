-- Disposable local PostgreSQL/Supabase database only; never use production data.
-- psql -v ON_ERROR_STOP=1 -v owner_id=<uuid> -v cashier_id=<uuid> -v outsider_id=<uuid> -f backend/tests/payment_advances_smoke.sql
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.cashier', :'cashier_id', true);
select set_config('test.outsider', :'outsider_id', true);

create or replace function pg_temp.test_invite_member(p_workspace uuid,p_user uuid,p_role text)
returns void language plpgsql security definer set search_path='' as $$
declare v_invitation uuid; v_token text; v_email text;
begin
 select u.email into v_email from auth.users u where u.id=p_user;
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 select i.invitation_id,i.invitation_token into v_invitation,v_token
 from public.envax_create_invitation(p_workspace,v_email,p_role) i;
 perform set_config('request.jwt.claim.sub',p_user::text,true);
 perform public.envax_accept_invitation(v_invitation,v_token);
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
end $$;

-- Keep this test-only helper owned by postgres so it can read synthetic Auth
-- identities while executing invite flows as the requested JWT subject.
set local role authenticated;

do $$
declare
 w uuid; other_w uuid; cash_account uuid; other_account uuid; party uuid; other_party uuid; wrong_party uuid;
 payment_id uuid; retry_id uuid; v_advance_id uuid; operation_id uuid; obligation_id uuid;
 wrong_party_obligation uuid; wrong_direction_obligation uuid; full_obligation uuid;
 original_payments bigint; original_operations bigint; original_obligations bigint;
 before_count bigint; remaining text; amount text; status text; target text; currency text;
 denied boolean; retry_key uuid:=gen_random_uuid(); cashier_invitation uuid; cashier_token text;
 reversal_payment uuid; reversal_obligation uuid; unallocated_payment uuid; unallocated_advance uuid;
 inactive_payment uuid; inactive_obligation uuid;
 outgoing_payment uuid; outgoing_advance uuid;
begin
 w:=public.envax_create_workspace('Payment advances smoke','business');
 other_w:=public.envax_create_workspace('Other advance workspace','business');
 cash_account:=public.envax_create_account(w,'Advance cash','bank');
 other_account:=public.envax_create_account(other_w,'Other advance cash','bank');
 party:=public.envax_create_counterparty(w,'Advance customer','customer',gen_random_uuid());
 wrong_party:=public.envax_create_counterparty(w,'Different customer','customer',gen_random_uuid());
 other_party:=public.envax_create_counterparty(other_w,'Other customer','customer',gen_random_uuid());
 payment_id:=public.envax_record_payment(w,cash_account,'in','transfer',1000,'COP',clock_timestamp(),gen_random_uuid(),'[]');
 select count(*) into original_payments from envax.payment where workspace_id=w;
 select count(*) into original_operations from envax.operation where workspace_id=w;
 select count(*) into original_obligations from envax.obligation where workspace_id=w;
 select count(*) into before_count from envax.account_posting where workspace_id=w;

 -- A formalization labels existing unallocated money and creates no new money/domain records.
 v_advance_id:=public.envax_register_payment_advance(w,payment_id,party,retry_key);
 retry_id:=public.envax_register_payment_advance(w,payment_id,party,retry_key);
 if v_advance_id is distinct from retry_id then raise exception 'ADVANCE_RETRY_NOT_IDEMPOTENT'; end if;
 if (select count(*) from envax.payment where workspace_id=w)<>original_payments
  or (select count(*) from envax.operation where workspace_id=w)<>original_operations
  or (select count(*) from envax.obligation where workspace_id=w)<>original_obligations then
  raise exception 'ADVANCE_CREATED_DUPLICATE_FINANCIAL_RECORD';
 end if;
 if (select count(*) from envax.account_posting where workspace_id=w)<>before_count then
  raise exception 'ADVANCE_CREATED_DUPLICATE_MOVEMENT'; end if;
 select a.amount_minor,a.remaining_minor,a.status,a.target_direction,a.currency
 into amount,remaining,status,target,currency
 from public.envax_list_payment_advances(w,50) a where a.advance_id=v_advance_id;
 if amount is distinct from '1000' or remaining is distinct from '1000' or status is distinct from 'available'
  or target is distinct from 'receivable' or currency is distinct from 'COP' then
  raise exception 'ADVANCE_AVAILABLE_BALANCE_OR_EXACT_TEXT_FAILED';
 end if;
 denied:=false;
 begin perform public.envax_register_payment_advance(w,payment_id,party,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'PAYMENT_ADVANCE_EXISTS' then raise; end if; denied:=true; end;
 if not denied then raise exception 'DUPLICATE_ADVANCE_ALLOWED'; end if;
 denied:=false;
 begin perform public.envax_register_payment_advance(w,payment_id,other_party,retry_key);
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; denied:=true; end;
 if not denied then raise exception 'ADVANCE_IDEMPOTENCY_PAYLOAD_CONFLICT_ALLOWED'; end if;

 -- Obligations are created by the existing API; the privileged local test fixture
 -- links their operations to counterparties without introducing a production write API.
 obligation_id:=public.envax_create_obligation(w,'sale','credit','receivable',700,'COP',current_date+10,'ADV-OK',gen_random_uuid());
 wrong_party_obligation:=public.envax_create_obligation(w,'sale','credit','receivable',100,'COP',current_date+10,'ADV-WRONG-PARTY',gen_random_uuid());
 wrong_direction_obligation:=public.envax_create_obligation(w,'purchase','credit','payable',100,'COP',current_date+10,'ADV-WRONG-DIR',gen_random_uuid());
 full_obligation:=public.envax_create_obligation(w,'sale','credit','receivable',1000,'COP',current_date+10,'ADV-FULL',gen_random_uuid());
 perform set_config('test.advance_obligation',obligation_id::text,true);
 perform set_config('test.advance_wrong_party_obligation',wrong_party_obligation::text,true);
 perform set_config('test.advance_wrong_direction_obligation',wrong_direction_obligation::text,true);
 perform set_config('test.advance_full_obligation',full_obligation::text,true);
 perform set_config('test.advance_workspace',w::text,true);
 perform set_config('test.advance_party',party::text,true);
 perform set_config('test.advance_payment',payment_id::text,true);
 perform set_config('test.advance_id',v_advance_id::text,true);

 wrong_direction_obligation:=public.envax_create_obligation(w,'purchase','credit','payable',100,'COP',current_date+10,'ADV-OUTGOING',gen_random_uuid());
 outgoing_payment:=public.envax_record_payment(w,cash_account,'out','transfer',100,'COP',clock_timestamp(),gen_random_uuid(),'[]');
 outgoing_advance:=public.envax_register_payment_advance(w,outgoing_payment,party,gen_random_uuid());
 perform set_config('test.advance_outgoing_payment',outgoing_payment::text,true);
 perform set_config('test.advance_outgoing_id',outgoing_advance::text,true);
 perform set_config('test.advance_outgoing_obligation',wrong_direction_obligation::text,true);

 -- Same idempotency key in another workspace is independent.
 perform public.envax_register_payment_advance(other_w,
  public.envax_record_payment(other_w,other_account,'in','transfer',300,'COP',clock_timestamp(),gen_random_uuid(),'[]'),
  other_party,retry_key);
 if (select count(*) from public.envax_list_payment_advances(other_w,50))<>1 then
  raise exception 'ADVANCE_WORKSPACE_ISOLATION_FAILED'; end if;
 if (select count(*) from public.envax_list_payment_advances(w,50))<>2 then
  raise exception 'ADVANCE_CROSS_WORKSPACE_LEAK'; end if;
 denied:=false;
 begin perform public.envax_register_payment_advance(w,
  public.envax_record_payment(w,cash_account,'in','transfer',25,'COP',clock_timestamp(),gen_random_uuid(),'[]'),
  other_party,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'COUNTERPARTY_NOT_FOUND' then raise; end if; denied:=true; end;
 if not denied then raise exception 'CROSS_WORKSPACE_COUNTERPARTY_ADVANCE_ALLOWED'; end if;

 -- The public RPC preserves exact bigint decimal text beyond JavaScript's safe integer.
 payment_id:=public.envax_record_payment(w,cash_account,'in','transfer',9007199254740993::bigint,'COP',clock_timestamp(),gen_random_uuid(),'[]');
 retry_id:=public.envax_register_payment_advance(w,payment_id,party,gen_random_uuid());
 if not exists(select 1 from public.envax_list_payment_advances(w,50) a
  where a.advance_id=retry_id and a.amount_minor='9007199254740993' and a.remaining_minor='9007199254740993') then
  raise exception 'ADVANCE_EXACT_DECIMAL_TEXT_ROUNDTRIP_FAILED'; end if;

 -- A payment with no remaining unapplied amount or with any current net allocation is invalid.
 perform public.envax_record_payment(w,cash_account,'in','transfer',50,'COP',clock_timestamp(),gen_random_uuid(),'[]');
 select p.id into reversal_payment from envax.payment p where p.workspace_id=w and p.amount_minor=50 order by p.created_at desc limit 1;
 perform public.envax_reverse_payment(w,reversal_payment,50,'[]',gen_random_uuid(),'fully returned');
 denied:=false;
 begin perform public.envax_register_payment_advance(w,reversal_payment,party,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'PAYMENT_ADVANCE_NO_UNAPPLIED_BALANCE' then raise; end if; denied:=true; end;
 if not denied then raise exception 'FULLY_REVERSED_PAYMENT_ADVANCE_ALLOWED'; end if;
 reversal_obligation:=public.envax_create_obligation(w,'sale','credit','receivable',1,'COP',current_date+10,'ADV-ALLOCATED',gen_random_uuid());
 perform public.envax_record_payment(w,cash_account,'in','transfer',10,'COP',clock_timestamp(),gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('obligation_id',reversal_obligation,'amount_minor',1)));
 select p.id into unallocated_payment from envax.payment p where p.workspace_id=w and p.amount_minor=10 order by p.created_at desc limit 1;
 denied:=false;
 begin perform public.envax_register_payment_advance(w,unallocated_payment,party,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'PAYMENT_ADVANCE_HAS_NET_ALLOCATIONS' then raise; end if; denied:=true; end;
 if not denied then raise exception 'PARTIALLY_ALLOCATED_PAYMENT_ADVANCE_ALLOWED'; end if;

 -- Reversing formerly-unallocated cash reduces the usable advance; it does not create a second posting.
 unallocated_payment:=public.envax_record_payment(w,cash_account,'in','transfer',200,'COP',clock_timestamp(),gen_random_uuid(),'[]');
 unallocated_advance:=public.envax_register_payment_advance(w,unallocated_payment,party,gen_random_uuid());
 perform public.envax_reverse_payment(w,unallocated_payment,75,'[]',gen_random_uuid(),'return unallocated advance');
 select a.amount_minor,a.remaining_minor,a.status into amount,remaining,status
 from public.envax_list_payment_advances(w,50) a where a.advance_id=unallocated_advance;
 if amount is distinct from '200' or remaining is distinct from '125' or status is distinct from 'partially_applied' then
  raise exception 'ADVANCE_UNALLOCATED_CASH_REVERSAL_FAILED'; end if;
 perform public.envax_reverse_payment(w,unallocated_payment,125,'[]',gen_random_uuid(),'return remainder');
 select a.remaining_minor,a.status into remaining,status from public.envax_list_payment_advances(w,50) a where a.advance_id=unallocated_advance;
 if remaining is distinct from '0' or status is distinct from 'reversed' then raise exception 'ADVANCE_CASH_FULL_REVERSAL_STATUS_FAILED'; end if;

 -- Active status of the linked counterparty is rechecked at allocation time.
 inactive_obligation:=public.envax_create_obligation(w,'sale','credit','receivable',10,'COP',current_date+10,'ADV-INACTIVE',gen_random_uuid());
 inactive_payment:=public.envax_record_payment(w,cash_account,'in','transfer',10,'COP',clock_timestamp(),gen_random_uuid(),'[]');
 perform public.envax_register_payment_advance(w,inactive_payment,party,gen_random_uuid());
 perform set_config('test.inactive_payment',inactive_payment::text,true);
 perform set_config('test.inactive_obligation',inactive_obligation::text,true);

 -- Cashier can list only advances backed by an explicitly authorized account; cannot classify one.
 perform pg_temp.test_invite_member(w,current_setting('test.cashier')::uuid,'cashier');
 perform public.envax_grant_account(w,cash_account,current_setting('test.cashier')::uuid,true);
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 if not exists(select 1 from public.envax_list_payment_advances(w,50) a where a.advance_id=v_advance_id) then
  raise exception 'AUTHORIZED_CASHIER_ADVANCE_READ_DENIED'; end if;
 denied:=false;
 begin perform public.envax_register_payment_advance(w,unallocated_payment,party,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; denied:=true; end;
 if not denied then raise exception 'CASHIER_ADVANCE_REGISTRATION_ALLOWED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_revoke_account(w,cash_account,current_setting('test.cashier')::uuid);
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 if exists(select 1 from public.envax_list_payment_advances(w,50)) then raise exception 'UNAUTHORIZED_ACCOUNT_ADVANCE_READ_LEAK'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 denied:=false;
 begin perform 1 from public.envax_list_payment_advances(w,50);
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; denied:=true; end;
 if not denied then raise exception 'OUTSIDER_ADVANCE_LIST_ALLOWED'; end if;
 denied:=false;
 begin perform public.envax_register_payment_advance(w,payment_id,party,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; denied:=true; end;
 if not denied then raise exception 'OUTSIDER_ADVANCE_REGISTRATION_ALLOWED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 if (select count(*) from envax.audit_event where workspace_id=w and action='payment.advance_registered')<>5 then
  raise exception 'ADVANCE_AUDIT_MISSING_OR_DUPLICATED'; end if;
 if has_table_privilege('authenticated','envax.payment_advance','UPDATE')
  or has_table_privilege('authenticated','envax.payment_advance','DELETE') then
  raise exception 'ADVANCE_IMMUTABILITY_PRIVILEGE_PRESENT'; end if;
 denied:=false;
 begin update envax.payment_advance set counterparty_id=other_party where workspace_id=w and id=v_advance_id;
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'ADVANCE_DIRECT_UPDATE_ALLOWED'; end if;
end $$;

-- Local test-only fixture: the current obligation RPC has no counterparty argument.
-- Attach explicit counterparties to the generated operations as postgres; production
-- behavior under test still flows through the authenticated allocation RPC/trigger.
set local role postgres;
update envax.operation op set counterparty_id=case op.external_ref
 when 'ADV-OK' then current_setting('test.advance_party')::uuid
 when 'ADV-WRONG-PARTY' then (select c.id from envax.counterparty c
  where c.workspace_id=current_setting('test.advance_workspace')::uuid and c.name='Different customer')
 when 'ADV-WRONG-DIR' then current_setting('test.advance_party')::uuid
 when 'ADV-OUTGOING' then current_setting('test.advance_party')::uuid
 when 'ADV-FULL' then current_setting('test.advance_party')::uuid
 when 'ADV-INACTIVE' then current_setting('test.advance_party')::uuid
 else op.counterparty_id end
where op.workspace_id=current_setting('test.advance_workspace')::uuid
 and op.external_ref in ('ADV-OK','ADV-WRONG-PARTY','ADV-WRONG-DIR','ADV-FULL','ADV-OUTGOING','ADV-INACTIVE');
set local role authenticated;

do $$
declare w uuid:=current_setting('test.advance_workspace')::uuid; payment_id uuid:=current_setting('test.advance_payment')::uuid;
 v_advance_id uuid:=current_setting('test.advance_id')::uuid; obligation_id uuid:=current_setting('test.advance_obligation')::uuid;
 wrong_party_obligation uuid:=current_setting('test.advance_wrong_party_obligation')::uuid;
 wrong_direction_obligation uuid:=current_setting('test.advance_wrong_direction_obligation')::uuid;
 full_obligation uuid:=current_setting('test.advance_full_obligation')::uuid;
 outgoing_payment uuid:=current_setting('test.advance_outgoing_payment')::uuid;
 outgoing_advance uuid:=current_setting('test.advance_outgoing_id')::uuid;
 outgoing_obligation uuid:=current_setting('test.advance_outgoing_obligation')::uuid;
 remaining text; amount text; status text; denied boolean;
begin
 -- All authorization and assignment checks occur when a future allocation is made.
 denied:=false;
 begin perform public.envax_apply_payment(w,current_setting('test.advance_payment')::uuid,gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('obligation_id',wrong_party_obligation,'amount_minor',1)));
 exception when raise_exception then if sqlerrm<>'PAYMENT_ADVANCE_COUNTERPARTY_MISMATCH' then raise; end if; denied:=true; end;
 if not denied then raise exception 'ADVANCE_WRONG_COUNTERPARTY_ALLOCATION_ALLOWED'; end if;
 denied:=false;
 begin perform public.envax_apply_payment(w,payment_id,gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('obligation_id',wrong_direction_obligation,'amount_minor',1)));
 exception when raise_exception then if sqlerrm<>'OBLIGATION_MISMATCH' then raise; end if; denied:=true; end;
 if not denied then raise exception 'ADVANCE_WRONG_DIRECTION_ALLOCATION_ALLOWED'; end if;

 select a.target_direction into status from public.envax_list_payment_advances(w,50) a where a.advance_id=outgoing_advance;
 if status is distinct from 'payable' then raise exception 'OUTGOING_ADVANCE_DIRECTION_NOT_PAYABLE'; end if;
 perform public.envax_apply_payment(w,outgoing_payment,gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('obligation_id',outgoing_obligation,'amount_minor',100)));
 select a.remaining_minor,a.status into remaining,status from public.envax_list_payment_advances(w,50) a where a.advance_id=outgoing_advance;
 if remaining is distinct from '0' or status is distinct from 'applied' then raise exception 'OUTGOING_ADVANCE_ALLOCATION_FAILED'; end if;

 perform public.envax_apply_payment(w,payment_id,gen_random_uuid(),jsonb_build_array(jsonb_build_object('obligation_id',obligation_id,'amount_minor',400)));
 select a.remaining_minor,a.status into remaining,status from public.envax_list_payment_advances(w,50) a where a.advance_id=v_advance_id;
 if remaining is distinct from '600' or status is distinct from 'partially_applied' then raise exception 'ADVANCE_PARTIAL_APPLICATION_FAILED'; end if;
 -- Reversing 100 of both allocation and money must not mint 100 of reusable advance.
 perform public.envax_reverse_payment(w,payment_id,100,
  jsonb_build_array(jsonb_build_object('obligation_id',obligation_id,'amount_minor',100)),gen_random_uuid(),'reverse applied cash');
 select a.remaining_minor into remaining from public.envax_list_payment_advances(w,50) a where a.advance_id=v_advance_id;
 if remaining is distinct from '600' then raise exception 'ADVANCE_REVERSAL_DOUBLE_COUNTED_CASH'; end if;
 select p.unapplied_minor into amount from public.envax_list_payments(w,50) p where p.id=payment_id;
 if amount is distinct from remaining then raise exception 'ADVANCE_BALANCE_DIVERGES_FROM_PAYMENT_LEDGER'; end if;
 perform public.envax_apply_payment(w,payment_id,gen_random_uuid(),jsonb_build_array(jsonb_build_object('obligation_id',obligation_id,'amount_minor',300)));
 select a.remaining_minor,a.status into remaining,status from public.envax_list_payment_advances(w,50) a where a.advance_id=v_advance_id;
 if remaining is distinct from '300' or status is distinct from 'partially_applied' then raise exception 'ADVANCE_SECOND_PARTIAL_APPLICATION_FAILED'; end if;
 perform public.envax_apply_payment(w,payment_id,gen_random_uuid(),jsonb_build_array(jsonb_build_object('obligation_id',full_obligation,'amount_minor',300)));
 select a.remaining_minor,a.status into remaining,status from public.envax_list_payment_advances(w,50) a where a.advance_id=v_advance_id;
 if remaining is distinct from '0' or status is distinct from 'applied' then raise exception 'ADVANCE_FULL_APPLICATION_FAILED'; end if;
 perform public.envax_reverse_payment(w,payment_id,600,
  jsonb_build_array(jsonb_build_object('obligation_id',obligation_id,'amount_minor',600)),gen_random_uuid(),'reverse remaining principal');
 perform public.envax_reverse_payment(w,payment_id,300,
  jsonb_build_array(jsonb_build_object('obligation_id',full_obligation,'amount_minor',300)),gen_random_uuid(),'reverse final principal');
 select a.remaining_minor,a.status into remaining,status from public.envax_list_payment_advances(w,50) a where a.advance_id=v_advance_id;
 if remaining is distinct from '0' or status is distinct from 'reversed' then raise exception 'ADVANCE_FULL_REVERSAL_STATUS_FAILED'; end if;

 -- Recheck inactive counterparties only after test fixtures and all valid allocations.
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_deactivate_counterparty(w,current_setting('test.advance_party')::uuid);
 denied:=false;
 begin perform public.envax_apply_payment(w,current_setting('test.inactive_payment')::uuid,gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('obligation_id',current_setting('test.inactive_obligation')::uuid,'amount_minor',1)));
 exception when raise_exception then if sqlerrm<>'PAYMENT_ADVANCE_COUNTERPARTY_INACTIVE' then raise; end if; denied:=true; end;
 if not denied then raise exception 'DEACTIVATED_ADVANCE_COUNTERPARTY_ALLOCATION_ALLOWED'; end if;
end $$;

-- Force the immutable trigger under the table owner rather than relying only on grants.
set local role postgres;
do $$
begin
 update envax.payment_advance set amount_minor=amount_minor+1
 where workspace_id=current_setting('test.advance_workspace')::uuid
  and id=current_setting('test.advance_id')::uuid;
 raise exception 'ADVANCE_DIRECT_UPDATE_ALLOWED';
exception when raise_exception then
 if sqlerrm<>'PAYMENT_ADVANCE_IMMUTABLE' then raise; end if;
end $$;

rollback;
