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
<<audit_test>>
declare w uuid; event_count integer; blocked boolean:=false; event_record record;
begin
 w:=public.envax_create_workspace('Audit read-only smoke','business');
 perform pg_temp.test_invite_member(w,current_setting('test.cashier')::uuid,'verifier');
 select count(*) into event_count from public.envax_list_audit_events(w,100,null,null);
 if event_count<2 then raise exception 'OWNER_AUDIT_READ_FAILED'; end if;
 select * into event_record from public.envax_list_audit_events(w,100,null,null) limit 1;
 if event_record.event_id is null or event_record.actor_id is null or event_record.action is null
  or event_record.entity_id is null or event_record.created_at is null then raise exception 'AUDIT_EVENT_FIELDS_MISSING'; end if;
 select count(*) into event_count from public.envax_list_audit_events(w,0,null,null);
 if event_count<>1 then raise exception 'AUDIT_PAGE_LIMIT_NOT_BOUNDED'; end if;
 if has_table_privilege(current_user,'envax.audit_event','INSERT') then raise exception 'AUDIT_TABLE_WRITE_GRANT_PRESENT'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 select count(*) into event_count from public.envax_list_audit_events(w,100,null,null);
 if event_count<2 then raise exception 'VERIFIER_AUDIT_READ_FAILED'; end if;
 select count(*) into event_count from envax.audit_event where workspace_id=w;
 if event_count<2 then raise exception 'VERIFIER_AUDIT_RLS_READ_FAILED'; end if;
 if has_table_privilege(current_user,'envax.audit_event','UPDATE') then raise exception 'VERIFIER_AUDIT_TABLE_UPDATE_GRANT_PRESENT'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 blocked:=false;
 begin perform public.envax_list_audit_events(w,100,null,null);
 exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OUTSIDER_AUDIT_READ_ALLOWED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 blocked:=false;
 begin perform public.envax_list_audit_events(w,100,now(),null);
 exception when raise_exception then if sqlerrm<>'INVALID_CURSOR' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'PARTIAL_AUDIT_CURSOR_ALLOWED'; end if;
 blocked:=false;
 begin perform public.envax_list_audit_events(w,100,now(),'9223372036854775808');
 exception when raise_exception then if sqlerrm<>'INVALID_CURSOR' then raise; end if; blocked:=true; end;
 if not blocked then raise exception 'OVERFLOW_AUDIT_CURSOR_ALLOWED'; end if;
end $$;
rollback;
