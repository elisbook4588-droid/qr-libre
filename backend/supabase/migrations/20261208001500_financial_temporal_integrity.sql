-- ENVAX Pay migration 15: enforce reversal and opening-time invariants at the
-- persisted-row boundary so every writer (including future RPCs) is covered.
begin;

create function envax.guard_allocation_reversal_amount()
returns trigger
language plpgsql security definer set search_path=''
as $$
declare
 v_payment_reversal_amount bigint;
 v_existing numeric;
begin
 select r.amount_minor into v_payment_reversal_amount
 from envax.payment_reversal r
 where r.workspace_id=new.workspace_id and r.id=new.payment_reversal_id
   and r.payment_id=new.payment_id
 for update;
 if not found then raise exception 'PAYMENT_REVERSAL_NOT_FOUND'; end if;

 select coalesce(sum(ar.amount_minor),0) into v_existing
 from envax.allocation_reversal ar
 where ar.workspace_id=new.workspace_id and ar.payment_reversal_id=new.payment_reversal_id;
 if v_existing+new.amount_minor>v_payment_reversal_amount then
  raise exception 'ALLOCATION_REVERSAL_EXCEEDS_PAYMENT_REVERSAL';
 end if;
 return new;
end $$;

create trigger allocation_reversal_amount_guard
before insert on envax.allocation_reversal
for each row execute function envax.guard_allocation_reversal_amount();

-- occurred_at and account_opening.effective_at are exact instants (timestamptz).
-- The opening instant is inclusive: an event at exactly effective_at is valid;
-- events strictly earlier than it are rejected. This keeps all account postings
-- in the interval represented by the explicit opening balance.
create function envax.guard_movement_not_before_opening()
returns trigger
language plpgsql security definer set search_path=''
as $$
declare
 v_account uuid;
 v_opened_at timestamptz;
 v_accounts uuid[];
begin
 if tg_table_name='payment' then
  v_accounts:=array[new.account_id];
 else
  v_accounts:=array[new.source_account_id,new.destination_account_id];
 end if;

 foreach v_account in array v_accounts loop
  select o.effective_at into v_opened_at
  from envax.account_opening o
  where o.workspace_id=new.workspace_id and o.account_id=v_account;
  if found and new.occurred_at<v_opened_at then
   raise exception 'MOVEMENT_BEFORE_ACCOUNT_OPENING'
    using detail='Movement timestamp must be greater than or equal to every applicable account opening timestamp.';
  end if;
 end loop;
 return new;
end $$;

create trigger payment_opening_time_guard
before insert or update of account_id,occurred_at on envax.payment
for each row execute function envax.guard_movement_not_before_opening();

create trigger transfer_opening_time_guard
before insert or update of source_account_id,destination_account_id,occurred_at on envax.internal_transfer
for each row execute function envax.guard_movement_not_before_opening();

revoke execute on function envax.guard_allocation_reversal_amount(),
 envax.guard_movement_not_before_opening() from public,anon,authenticated;

commit;
