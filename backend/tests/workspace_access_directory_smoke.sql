-- psql -v ON_ERROR_STOP=1 -v owner_id=<uuid> -v cashier_id=<uuid> -v outsider_id=<uuid> -f backend/tests/workspace_access_directory_smoke.sql
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.cashier', :'cashier_id', true);
select set_config('test.outsider', :'outsider_id', true);
set local role authenticated;

do $$
declare
 w uuid; invitation uuid; token text; members_count integer; invite_count integer; denied boolean;
 result_email text; result_role text; signature text;
begin
 w:=public.envax_create_workspace('Access directory smoke','business');
 select i.invitation_id,i.invitation_token into invitation,token
 from public.envax_create_invitation(w,'envax-cashier-test@example.invalid','cashier') i;
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 perform public.envax_accept_invitation(invitation,token);
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);

 select count(*) into members_count from public.envax_list_members(w);
 if members_count<>2 then raise exception 'MEMBER_DIRECTORY_INCOMPLETE'; end if;
 if not exists(select 1 from public.envax_list_members(w) m
  where m.user_id=current_setting('test.cashier')::uuid and m.email='envax-cashier-test@example.invalid' and m.role='cashier' and m.active) then
  raise exception 'MEMBER_DIRECTORY_FIELDS_MISSING';
 end if;

 perform public.envax_create_invitation(w,'new-person@example.invalid','seller');
 select count(*) into invite_count from public.envax_list_invitations(w);
 if invite_count<>1 then raise exception 'INVITATION_DIRECTORY_INCOMPLETE'; end if;
 select i.email,i.role into result_email,result_role from public.envax_list_invitations(w) i limit 1;
 if result_email<>'new-person@example.invalid' or result_role<>'seller' then
  raise exception 'INVITATION_DIRECTORY_FIELDS_MISSING';
 end if;
 signature:=pg_get_function_result('public.envax_list_invitations(uuid)'::regprocedure);
 if signature ilike '%token%' then raise exception 'INVITATION_TOKEN_EXPOSED_BY_DIRECTORY'; end if;
 if has_table_privilege('authenticated','envax.workspace_invitation','select') then
  raise exception 'INVITATION_TABLE_EXPOSED';
 end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 denied:=false;
 begin
  perform 1 from public.envax_list_members(w);
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  denied:=true;
 end;
 if not denied then raise exception 'CASHIER_READ_MEMBER_DIRECTORY_ALLOWED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_change_member_role(w,current_setting('test.cashier')::uuid,'admin');
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 select count(*) into members_count from public.envax_list_members(w);
 if members_count<>2 then raise exception 'ADMIN_DIRECTORY_ACCESS_DENIED'; end if;
 perform public.envax_create_invitation(w,'another-person@example.invalid','cashier');

 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 denied:=false;
 begin
  perform 1 from public.envax_list_invitations(w);
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  denied:=true;
 end;
 if not denied then raise exception 'OUTSIDER_READ_INVITATION_DIRECTORY_ALLOWED'; end if;
end $$;

rollback;
