-- Disposable local Supabase database only; never use production data.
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
<<balance_test>>
declare
 w uuid; cash_account uuid; bank_account uuid; historic_account uuid; later_account uuid;
 cash_opening uuid; bank_opening uuid; payment_out uuid; payment_in uuid; adjustment_id uuid;
 balance numeric; initialized boolean; visible_count integer; blocked boolean; movement_count bigint;
 opened_at timestamptz:=clock_timestamp()-interval '3 days';
 key_id uuid:=gen_random_uuid(); retry_id uuid; adjustment_key uuid:=gen_random_uuid();
begin
 w:=public.envax_create_workspace('Account balance smoke','business');
 cash_account:=public.envax_create_account(w,'Cash balance','cash');
 bank_account:=public.envax_create_account(w,'Bank balance','bank');
 historic_account:=public.envax_create_account(w,'Historic account','other');
 later_account:=public.envax_create_account(w,'Later opened account','other');

 cash_opening:=public.envax_record_opening_balance(w,cash_account,100000,'COP',opened_at,key_id);
 retry_id:=public.envax_record_opening_balance(w,cash_account,100000,'COP',opened_at,key_id);
 if retry_id<>cash_opening then raise exception 'OPENING_BALANCE_IDEMPOTENCY_FAILED'; end if;
 blocked:=false;
 begin perform public.envax_record_opening_balance(w,cash_account,90000,'COP',opened_at,key_id);
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OPENING_BALANCE_PAYLOAD_CONFLICT_NOT_BLOCKED'; end if;
 blocked:=false;
 begin perform public.envax_record_opening_balance(w,cash_account,100000,'COP',opened_at,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'OPENING_BALANCE_EXISTS' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'SECOND_OPENING_BALANCE_ALLOWED'; end if;
 perform public.envax_record_opening_balance(w,bank_account,0,'COP',opened_at,gen_random_uuid());
 perform public.envax_record_opening_balance(w,later_account,5000,'COP',opened_at+interval '1 day',gen_random_uuid());

 -- Opening timestamps are inclusive: postings at the exact effective instant are valid.
 perform public.envax_record_payment(w,cash_account,'in','cash',1000,'COP',opened_at,gen_random_uuid(),'[]');
 perform public.envax_record_internal_transfer(w,cash_account,bank_account,1000,'COP',opened_at,gen_random_uuid());

 -- Payment posting before opening is rejected atomically through the public RPC.
 select count(*) into movement_count from envax.payment p where p.workspace_id=w and p.account_id=cash_account;
 blocked:=false;
 begin perform public.envax_record_payment(w,cash_account,'out','cash',1000,'COP',opened_at-interval '1 microsecond',gen_random_uuid(),'[]');
 exception when raise_exception then if sqlerrm<>'MOVEMENT_BEFORE_ACCOUNT_OPENING' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'PAYMENT_BEFORE_OPENING_ALLOWED'; end if;
 if (select count(*) from envax.payment p where p.workspace_id=w and p.account_id=cash_account)<>movement_count then
  raise exception 'REJECTED_BACKDATED_PAYMENT_MUTATED_HISTORY';
 end if;

 -- The guard checks both transfer accounts, not just source or destination.
 select count(*) into movement_count from envax.internal_transfer t where t.workspace_id=w;
 blocked:=false;
 begin perform public.envax_record_internal_transfer(w,cash_account,later_account,1000,'COP',opened_at+interval '12 hours',gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'MOVEMENT_BEFORE_ACCOUNT_OPENING' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'TRANSFER_BEFORE_DESTINATION_OPENING_ALLOWED'; end if;
 if (select count(*) from envax.internal_transfer t where t.workspace_id=w)<>movement_count then
  raise exception 'REJECTED_BACKDATED_DESTINATION_TRANSFER_MUTATED_HISTORY';
 end if;
 blocked:=false;
 begin perform public.envax_record_internal_transfer(w,later_account,cash_account,1000,'COP',opened_at+interval '12 hours',gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'MOVEMENT_BEFORE_ACCOUNT_OPENING' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'TRANSFER_BEFORE_SOURCE_OPENING_ALLOWED'; end if;
 if (select count(*) from envax.internal_transfer t where t.workspace_id=w)<>movement_count then
  raise exception 'REJECTED_BACKDATED_SOURCE_TRANSFER_MUTATED_HISTORY';
 end if;

 payment_out:=public.envax_record_payment(w,cash_account,'out','cash',20000,'COP',opened_at+interval '1 day',gen_random_uuid(),'[]');
 payment_in:=public.envax_record_payment(w,cash_account,'in','cash',10000,'COP',opened_at+interval '2 days',gen_random_uuid(),'[]');
 perform public.envax_reverse_payment(w,payment_out,5000,'[]',gen_random_uuid(),'Opening balance smoke');
 perform public.envax_record_internal_transfer(w,cash_account,bank_account,15000,'COP',opened_at+interval '2 days',gen_random_uuid());

 select b.balance_minor,b.initialized into balance,initialized
 from public.envax_list_account_balances(w) b where b.account_id=cash_account;
 if not initialized or balance<>80000 then raise exception 'CASH_BALANCE_MISSING_REVERSAL_OR_TRANSFER'; end if;
 select b.balance_minor,b.initialized into balance,initialized
 from public.envax_list_account_balances(w) b where b.account_id=bank_account;
 if not initialized or balance<>16000 then raise exception 'BANK_BALANCE_MISSING_TRANSFER'; end if;
 select b.balance_minor,b.initialized into balance,initialized
 from public.envax_list_account_balances(w) b where b.account_id=historic_account;
 if initialized or balance is not null then raise exception 'UNINITIALIZED_ACCOUNT_BALANCE_INVENTED'; end if;
 if not exists(select 1 from public.envax_list_account_postings(w,100)
  where movement_id=cash_opening and movement_type='account_opening' and debit_minor=100000 and credit_minor=0) then
  raise exception 'OPENING_BALANCE_NOT_IN_SUBLEDGER';
 end if;
 if not exists(select 1 from public.envax_list_account_postings(w,100)
  where movement_id=cash_opening and movement_type='account_opening'
   and ledger_account='opening_balance_equity' and debit_minor=0 and credit_minor=100000) then
  raise exception 'OPENING_BALANCE_LEDGER_NOT_BALANCED';
 end if;

 adjustment_id:=public.envax_record_account_adjustment(w,cash_account,3000,'Ajuste conteo de caja',opened_at+interval '2 days',adjustment_key);
 if public.envax_record_account_adjustment(w,cash_account,3000,'Ajuste conteo de caja',opened_at+interval '2 days',adjustment_key)<>adjustment_id then
  raise exception 'ACCOUNT_ADJUSTMENT_IDEMPOTENCY_FAILED';
 end if;
 blocked:=false;
 begin perform public.envax_record_account_adjustment(w,cash_account,4000,'Ajuste conteo de caja',opened_at+interval '2 days',adjustment_key);
 exception when raise_exception then if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'ACCOUNT_ADJUSTMENT_PAYLOAD_CONFLICT_NOT_BLOCKED'; end if;
 perform public.envax_record_account_adjustment(w,cash_account,-1000,'Corrección segundo conteo',opened_at+interval '2 days',gen_random_uuid());
 select b.balance_minor into balance from public.envax_list_account_balances(w) b where b.account_id=cash_account;
 if balance<>82000 then raise exception 'ACCOUNT_ADJUSTMENT_NOT_IN_BALANCE'; end if;
 if not exists(select 1 from public.envax_list_account_postings(w,100) p
  where p.movement_id=adjustment_id and p.movement_type='account_adjustment'
  and p.ledger_account='balance_adjustment_equity' and p.credit_minor=3000 and p.debit_minor=0) then
  raise exception 'ACCOUNT_ADJUSTMENT_NOT_BALANCED_IN_SUBLEDGER';
 end if;

 perform public.envax_record_payment(w,historic_account,'out','other',1000,'COP',opened_at+interval '1 day',gen_random_uuid(),'[]');
 blocked:=false;
 begin perform public.envax_record_opening_balance(w,historic_account,20000,'COP',opened_at+interval '2 days',gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'OPENING_AFTER_ACTIVITY' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OPENING_AFTER_EXISTING_MOVEMENT_ALLOWED'; end if;
 blocked:=false;
 begin perform public.envax_record_opening_balance(w,historic_account,-1,'COP',opened_at,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'INVALID_OPENING_BALANCE' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'NEGATIVE_OPENING_BALANCE_ALLOWED'; end if;
 blocked:=false;
 begin perform public.envax_record_opening_balance(w,historic_account,1,'USD',opened_at,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'ACCOUNT_OR_CURRENCY_MISMATCH' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OPENING_CURRENCY_MISMATCH_ALLOWED'; end if;

 perform pg_temp.test_invite_member(w,current_setting('test.cashier')::uuid,'cashier');
 perform public.envax_grant_account(w,cash_account,current_setting('test.cashier')::uuid,true);
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 select count(*) into visible_count from public.envax_list_account_balances(w);
 if visible_count<>1 then raise exception 'ACCOUNT_BALANCE_PERMISSION_FILTER_FAILED'; end if;
 blocked:=false;
 begin perform public.envax_record_opening_balance(w,bank_account,100,'COP',opened_at,gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'CASHIER_OPENING_BALANCE_WRITE_ALLOWED'; end if;
 blocked:=false;
 begin perform public.envax_record_account_adjustment(w,cash_account,100,'Intento no autorizado',opened_at+interval '2 days',gen_random_uuid());
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'CASHIER_ACCOUNT_ADJUSTMENT_WRITE_ALLOWED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 blocked:=false;
 begin perform public.envax_list_account_balances(w);
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OUTSIDER_ACCOUNT_BALANCE_READ_ALLOWED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 if (select count(*) from envax.audit_event where workspace_id=w and action='account.opening_balance_recorded')<>3
  or (select count(*) from envax.audit_event where workspace_id=w and action='account.balance_adjusted')<>2 then
  raise exception 'ACCOUNT_BALANCE_AUDIT_MISSING_OR_DUPLICATED';
 end if;
 if has_table_privilege(current_user,'envax.account_opening','UPDATE') or has_table_privilege(current_user,'envax.account_opening','DELETE') then
  raise exception 'OPENING_BALANCE_MUTATION_GRANT_PRESENT';
 end if;
end $$;
rollback;
