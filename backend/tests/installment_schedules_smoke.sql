-- Disposable local Supabase database only. Never use production financial data.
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
set local role authenticated;
do $$
declare
 w uuid; other_w uuid; account_id uuid; receivable uuid; payable uuid; admin_obligation uuid; schedule_id uuid;
 retry_id uuid; payment_one uuid; payment_two uuid; key_id uuid:=gen_random_uuid();
 installments jsonb; blocked boolean:=false; row_count integer; paid numeric; balance numeric; state text;
 reversal_id uuid; initial_schedule_rows integer;
begin
 w:=public.envax_create_workspace('Installment smoke','business');
 other_w:=public.envax_create_workspace('Other installment workspace','business');
 account_id:=public.envax_create_account(w,'Installment cash','cash');
 receivable:=public.envax_create_obligation(w,'sale','credit','receivable',1000,'COP',current_date+30,'INST-AR',gen_random_uuid());
 payable:=public.envax_create_obligation(w,'purchase','credit','payable',900,'COP',current_date+30,'INST-AP',gen_random_uuid());
 admin_obligation:=public.envax_create_obligation(w,'sale','credit','receivable',10,'COP',current_date+30,'INST-ADMIN',gen_random_uuid());
 installments:=jsonb_build_array(
  jsonb_build_object('due_date',(current_date+1)::text,'amount_minor',400),
  jsonb_build_object('due_date',(current_date+2)::text,'amount_minor',600));

 schedule_id:=public.envax_create_installment_schedule(w,receivable,installments,key_id);
 retry_id:=public.envax_create_installment_schedule(w,receivable,installments,key_id);
 if retry_id is distinct from schedule_id then raise exception 'SCHEDULE_RETRY_NOT_IDEMPOTENT'; end if;
 select count(*) into initial_schedule_rows from envax.installment_schedule s where s.workspace_id=w and s.obligation_id=receivable;
 if initial_schedule_rows<>1 then raise exception 'RETRY_CREATED_DUPLICATE_SCHEDULE'; end if;

 -- An idempotency key bound to different inputs must fail; a second key for
 -- the same obligation must not permit rewriting the original schedule.
 blocked:=false;
 begin
  perform public.envax_create_installment_schedule(w,receivable,
   jsonb_build_array(jsonb_build_object('due_date',(current_date+1)::text,'amount_minor',500),
    jsonb_build_object('due_date',(current_date+2)::text,'amount_minor',500)),key_id);
 exception when raise_exception then
  if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'IDEMPOTENCY_CONFLICT_NOT_REJECTED'; end if;
 blocked:=false;
 begin
  perform public.envax_create_installment_schedule(w,receivable,installments,gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'DUPLICATE_SCHEDULE' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'DUPLICATE_SCHEDULE_NOT_REJECTED'; end if;

 -- Invalid sum, date ordering, non-positive amount, and malformed inputs.
 blocked:=false;
 begin
  perform public.envax_create_installment_schedule(w,payable,
   jsonb_build_array(jsonb_build_object('due_date',(current_date+1)::text,'amount_minor',400),
    jsonb_build_object('due_date',(current_date+2)::text,'amount_minor',499)),gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'INSTALLMENT_TOTAL_MISMATCH' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'INSTALLMENT_TOTAL_MISMATCH_NOT_REJECTED'; end if;
 blocked:=false;
 begin
  perform public.envax_create_installment_schedule(w,payable,
   jsonb_build_array(jsonb_build_object('due_date',(current_date+2)::text,'amount_minor',400),
    jsonb_build_object('due_date',(current_date+1)::text,'amount_minor',500)),gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'INSTALLMENT_DATE_ORDER' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'INSTALLMENT_DATE_ORDER_NOT_REJECTED'; end if;
 blocked:=false;
 begin
  perform public.envax_create_installment_schedule(w,payable,
   jsonb_build_array(jsonb_build_object('due_date',(current_date+1)::text,'amount_minor',0),
    jsonb_build_object('due_date',(current_date+2)::text,'amount_minor',900)),gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'INVALID_INSTALLMENTS' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'NON_POSITIVE_INSTALLMENT_ALLOWED'; end if;
 blocked:=false;
 begin
  perform public.envax_create_installment_schedule(w,payable,
   jsonb_build_array(jsonb_build_object('due_date','2026-02-30','amount_minor',400),
    jsonb_build_object('due_date',(current_date+2)::text,'amount_minor',500)),gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'INVALID_INSTALLMENTS' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'INVALID_INSTALLMENT_DATE_ALLOWED'; end if;
 blocked:=false;
 begin
  perform public.envax_create_installment_schedule(w,payable,
   jsonb_build_array(jsonb_build_object('due_date',(current_date+1)::text,'amount_minor',400.5),
    jsonb_build_object('due_date',(current_date+2)::text,'amount_minor',499.5)),gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'INVALID_INSTALLMENTS' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'NON_INTEGER_INSTALLMENT_AMOUNT_ALLOWED'; end if;

 -- Installment allocations are derived in payment occurred_at/id order.
 payment_one:=public.envax_record_payment(w,account_id,'in','cash',300,'COP',now(),gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('obligation_id',receivable,'amount_minor',300)));
 select i.paid_minor,i.balance_minor,i.status into paid,balance,state
 from public.envax_list_installment_schedules(w) i where i.obligation_id=receivable and i.installment_number=1;
 if paid<>300 or balance<>100 or state<>'partial' then raise exception 'PARTIAL_INSTALLMENT_ALLOCATION_FAILED'; end if;
 select i.paid_minor,i.balance_minor,i.status into paid,balance,state
 from public.envax_list_installment_schedules(w) i where i.obligation_id=receivable and i.installment_number=2;
 if paid<>0 or balance<>600 or state<>'pending' then raise exception 'UNPAID_INSTALLMENT_DERIVATION_FAILED'; end if;

 payment_two:=public.envax_record_payment(w,account_id,'in','cash',700,'COP',now()+interval '1 second',gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('obligation_id',receivable,'amount_minor',700)));
 if exists(select 1 from public.envax_list_installment_schedules(w) i
  where i.obligation_id=receivable and (i.paid_minor<>i.amount_minor or i.balance_minor<>0 or i.status<>'paid')) then
  raise exception 'FULL_INSTALLMENT_PAYMENT_FAILED';
 end if;

 reversal_id:=public.envax_reverse_payment(w,payment_two,500,
  jsonb_build_array(jsonb_build_object('obligation_id',receivable,'amount_minor',500)),gen_random_uuid(),'installment reversal');
 select i.paid_minor,i.balance_minor,i.status into paid,balance,state
 from public.envax_list_installment_schedules(w) i where i.obligation_id=receivable and i.installment_number=1;
 if paid<>400 or balance<>0 or state<>'paid' then raise exception 'REVERSAL_REASSIGNMENT_TO_FIRST_INSTALLMENT_FAILED'; end if;
 select i.paid_minor,i.balance_minor,i.status into paid,balance,state
 from public.envax_list_installment_schedules(w) i where i.obligation_id=receivable and i.installment_number=2;
 if paid<>100 or balance<>500 or state<>'partial' then raise exception 'REVERSAL_DID_NOT_REOPEN_INSTALLMENT'; end if;

 -- Payable schedules derive their direction/reference/currency from the immutable obligation.
 perform public.envax_create_installment_schedule(w,payable,
  jsonb_build_array(jsonb_build_object('due_date',(current_date+3)::text,'amount_minor',450),
   jsonb_build_object('due_date',(current_date+3)::text,'amount_minor',450)),gen_random_uuid());
 if not exists(select 1 from public.envax_list_installment_schedules(w) i
  where i.obligation_id=payable and i.direction='payable' and i.reference='INST-AP' and i.currency='COP') then
  raise exception 'PAYABLE_SCHEDULE_METADATA_MISSING';
 end if;

 -- Schedules are append-only; direct clients have read-only access.
 if has_table_privilege('authenticated','envax.installment_schedule','UPDATE')
  or has_table_privilege('authenticated','envax.installment_schedule','DELETE')
  or has_table_privilege('authenticated','envax.installment','UPDATE')
  or has_table_privilege('authenticated','envax.installment','DELETE') then
  raise exception 'INSTALLMENT_HISTORY_MUTABLE_BY_CLIENT';
 end if;

 perform pg_temp.test_invite_member(w,current_setting('test.cashier')::uuid,'cashier');
 perform public.envax_grant_account(w,account_id,current_setting('test.cashier')::uuid,true);
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 select count(*) into row_count from public.envax_list_installment_schedules(w);
 if row_count<>4 then raise exception 'AUTHORIZED_OPERATIONS_READER_CANNOT_LIST_SCHEDULES'; end if;
 blocked:=false;
 begin
  perform public.envax_create_installment_schedule(w,public.envax_create_obligation(w,'sale','credit','receivable',10,'COP',current_date+10,'CASHIER',gen_random_uuid()),
   jsonb_build_array(jsonb_build_object('due_date',(current_date+4)::text,'amount_minor',10)),gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'CASHIER_CREATED_INSTALLMENT_SCHEDULE'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_change_member_role(w,current_setting('test.cashier')::uuid,'admin');
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 perform public.envax_create_installment_schedule(w,admin_obligation,
  jsonb_build_array(jsonb_build_object('due_date',(current_date+4)::text,'amount_minor',10)),gen_random_uuid());
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 blocked:=false;
 begin
  perform * from public.envax_list_installment_schedules(w);
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true;
 end;
 if not blocked then raise exception 'OUTSIDER_READ_INSTALLMENT_SCHEDULE'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 if exists(select 1 from public.envax_list_installment_schedules(other_w)) then raise exception 'WORKSPACE_INSTALLMENT_LEAK'; end if;

 if (select count(*) from envax.installment i join envax.installment_schedule s
  on s.workspace_id=i.workspace_id and s.id=i.schedule_id
  where s.workspace_id=w and s.obligation_id=receivable)<>2 then raise exception 'INSTALLMENT_HISTORY_MUTATED'; end if;
end $$;
rollback;
