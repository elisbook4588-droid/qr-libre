-- Disposable local PostgreSQL/Supabase database only; never use production data.
-- psql -v ON_ERROR_STOP=1 -v owner_id=<uuid> -v cashier_id=<uuid> -v outsider_id=<uuid> -f backend/tests/counterparties_smoke.sql
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.cashier', :'cashier_id', true);
select set_config('test.outsider', :'outsider_id', true);
set local role authenticated;

do $$
declare
 w uuid; other_w uuid; party uuid; other_party uuid; cashier_party uuid; operation_id uuid; retry_id uuid;
 invitation_id uuid; invitation_token text;
 key uuid:=gen_random_uuid(); cashier_key uuid:=gen_random_uuid(); denied boolean;
begin
 w:=public.envax_create_workspace('Counterparty smoke','business');
 select i.invitation_id,i.invitation_token into invitation_id,invitation_token
 from public.envax_create_invitation(w,'envax-cashier-test@example.invalid','cashier') i;
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 perform public.envax_accept_invitation(invitation_id,invitation_token);
 other_w:=public.envax_create_workspace('Other counterparty smoke','business');
 other_party:=public.envax_create_counterparty(other_w,'Remote','other',gen_random_uuid());
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);

 party:=public.envax_create_counterparty(w,'Acme','customer',key);
 retry_id:=public.envax_create_counterparty(w,'Acme','customer',key);
 if party<>retry_id then raise exception 'COUNTERPARTY_IDEMPOTENCY_FAILED'; end if;
 denied:=false;
 begin
  perform public.envax_create_counterparty(w,'Different','customer',key);
 exception when raise_exception then
  if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if;
  denied:=true;
 end;
 if not denied then raise exception 'COUNTERPARTY_PAYLOAD_CONFLICT_NOT_BLOCKED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 cashier_party:=public.envax_create_counterparty(w,'Cash Sale','customer',cashier_key);
 if cashier_party is null then raise exception 'CASHIER_COUNTERPARTY_CREATE_FAILED'; end if;
 denied:=false;
 begin
  perform public.envax_create_counterparty(w,'Acme','customer',key);
 exception when raise_exception then
  if sqlerrm<>'IDEMPOTENCY_CONFLICT' then raise; end if;
  denied:=true;
 end;
 if not denied then raise exception 'COUNTERPARTY_ACTOR_CONFLICT_NOT_BLOCKED'; end if;
 if (select count(*) from public.envax_list_counterparties(w))<>2 then
  raise exception 'COUNTERPARTY_LIST_OR_WORKSPACE_SCOPE_FAILED';
 end if;
 if has_column_privilege('authenticated','envax.counterparty','request_payload','select') then
  raise exception 'COUNTERPARTY_RAW_PAYLOAD_EXPOSED';
 end if;
 denied:=false;
 begin
  perform public.envax_deactivate_counterparty(w,party);
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  denied:=true;
 end;
 if not denied then raise exception 'CASHIER_DEACTIVATION_ALLOWED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 denied:=false;
 begin
  perform 1 from public.envax_list_counterparties(w);
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  denied:=true;
 end;
 if not denied then raise exception 'OUTSIDER_COUNTERPARTY_READ_ALLOWED'; end if;
 denied:=false;
 begin
  perform public.envax_create_counterparty(w,'Intruder','other',gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  denied:=true;
 end;
 if not denied then raise exception 'OUTSIDER_COUNTERPARTY_WRITE_ALLOWED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 denied:=false;
 begin
  perform public.envax_create_counterparty(other_w,'Cross workspace','other',gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  denied:=true;
 end;
 if not denied then raise exception 'CROSS_WORKSPACE_COUNTERPARTY_WRITE_ALLOWED'; end if;
 -- Existing composite FK remains intact: an operation cannot point at another workspace's party.
 denied:=false;
 begin
  perform public.envax_record_operation(w,'sale',1000,'COP','in','cash',null,other_party,'open',gen_random_uuid());
 exception when foreign_key_violation then denied:=true;
 end;
 if not denied then raise exception 'CROSS_WORKSPACE_OPERATION_COUNTERPARTY_ALLOWED'; end if;

 perform public.envax_deactivate_counterparty(w,party);
 if exists(select 1 from public.envax_list_counterparties(w) where counterparty_id=party and active) then
  raise exception 'COUNTERPARTY_DEACTIVATION_NOT_VISIBLE';
 end if;
 if (select count(*) from public.envax_list_counterparties(w) where counterparty_id=party)<>1 then
  raise exception 'DEACTIVATED_COUNTERPARTY_HISTORY_REMOVED';
 end if;
 denied:=false;
 begin
  perform public.envax_record_operation(w,'sale',1000,'COP','in','cash',null,party,'open',gen_random_uuid());
 exception when raise_exception then
  if sqlerrm<>'COUNTERPARTY_INACTIVE' then raise; end if;
  denied:=true;
 end;
 if not denied then raise exception 'OPERATION_WITH_INACTIVE_COUNTERPARTY_ALLOWED'; end if;
 operation_id:=public.envax_record_operation(w,'sale',1000,'COP','in','cash',null,cashier_party,'open',gen_random_uuid());
 if operation_id is null then raise exception 'ACTIVE_COUNTERPARTY_OPERATION_FAILED'; end if;
 if (select count(*) from envax.audit_event where workspace_id=w and action in ('counterparty.created','counterparty.deactivated'))<>3 then
  raise exception 'COUNTERPARTY_AUDIT_MISSING_OR_DUPLICATED';
 end if;
end $$;
rollback;
