-- Disposable local Supabase database only. Never use production identities.
-- psql -v ON_ERROR_STOP=1 -v owner_id=<uuid> -v cashier_id=<uuid> -v outsider_id=<uuid> -f backend/tests/workspace_access_smoke.sql
\set ON_ERROR_STOP on
begin;

-- Synthetic fixture setup: only the disposable local Auth database is touched.
insert into auth.users(id,aud,role,email) values
 ('10000000-0000-4000-8000-000000000004','authenticated','authenticated','envax-invitee-test@example.invalid'),
 ('10000000-0000-4000-8000-000000000005','authenticated','authenticated','envax-admin-target-test@example.invalid'),
 ('10000000-0000-4000-8000-000000000006','authenticated','authenticated','envax-pending-admin-test@example.invalid'),
 ('10000000-0000-4000-8000-000000000007','authenticated','authenticated','envax-expiring-test@example.invalid')
on conflict(id) do update set email=excluded.email;
update auth.users set email_confirmed_at=now()
where id in ('10000000-0000-4000-8000-000000000004','10000000-0000-4000-8000-000000000005','10000000-0000-4000-8000-000000000006','10000000-0000-4000-8000-000000000007');
update auth.users set email='envax-unverified-test@example.invalid',email_confirmed_at=null
where id=:'outsider_id'::uuid;
update auth.users set email_confirmed_at=now() where id=:'cashier_id'::uuid;

select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.admin', :'cashier_id', true);
select set_config('test.invitee', '10000000-0000-4000-8000-000000000004', true);
select set_config('test.admin_target', '10000000-0000-4000-8000-000000000005', true);
select set_config('test.pending_admin', '10000000-0000-4000-8000-000000000006', true);
select set_config('test.expiring', '10000000-0000-4000-8000-000000000007', true);
select set_config('test.outsider', :'outsider_id', true);
set local role authenticated;

do $$
declare
 w uuid; personal_workspace uuid; invitation_id uuid; token text; expires timestamptz;
 admin_invitation uuid; admin_token text;
 rejected boolean; actor uuid; current_role text; member_count integer; audit_count integer;
begin
 w:=public.envax_create_workspace('Workspace access smoke','business');
 personal_workspace:=public.envax_create_workspace('Private personal smoke','personal');

 -- Legacy owner API is retained, but invitations never return a persisted secret.
 select i.invitation_id,i.invitation_token,i.expires_at into invitation_id,token,expires
 from public.envax_create_invitation(w,' ENVAX-INVITEE-TEST@example.invalid ','cashier',interval '7 days') i;
 if invitation_id is null or token is null or length(token)<64 or expires<=now() then
  raise exception 'INVITATION_NOT_CREATED_SECURELY';
 end if;
 if has_table_privilege('authenticated','envax.workspace_invitation','select') then
  raise exception 'INVITATION_STORAGE_EXPOSED_TO_CLIENT';
 end if;

 -- A valid token is insufficient before verified email matches the invite.
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 rejected:=false;
 begin
  perform public.envax_accept_invitation(invitation_id,token);
 exception when raise_exception then
  if sqlerrm<>'EMAIL_NOT_VERIFIED' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'UNVERIFIED_EMAIL_ACCEPTED'; end if;

 -- Verified but mismatched identity cannot redeem the invite.
 perform set_config('request.jwt.claim.sub',current_setting('test.admin'),true);
 rejected:=false;
 begin
  perform public.envax_accept_invitation(invitation_id,token);
 exception when raise_exception then
  if sqlerrm<>'INVITATION_EMAIL_MISMATCH' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'MISMATCHED_EMAIL_ACCEPTED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.invitee'),true);
 perform public.envax_accept_invitation(invitation_id,token);
 if (select m.role from envax.member m where m.workspace_id=w and m.user_id=current_setting('test.invitee')::uuid)<>'cashier' then
  raise exception 'INVITATION_ROLE_NOT_APPLIED';
 end if;
 rejected:=false;
 begin
  perform public.envax_accept_invitation(invitation_id,token);
 exception when raise_exception then
  if sqlerrm<>'INVITATION_NOT_PENDING' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'INVITATION_TOKEN_REUSED'; end if;

 -- Owner can assign admin but cannot create/assign an owner via invite or role API.
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 if has_function_privilege('authenticated','public.envax_add_member(uuid,uuid,text)','execute') then
  raise exception 'LEGACY_DIRECT_MEMBER_ADD_STILL_ENABLED';
 end if;
 select i.invitation_id,i.invitation_token into invitation_id,token
 from public.envax_create_invitation(w,'envax-admin-target-test@example.invalid','admin',interval '7 days') i;
 perform set_config('request.jwt.claim.sub',current_setting('test.admin_target'),true);
 perform public.envax_accept_invitation(invitation_id,token);
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 rejected:=false;
 begin
  perform public.envax_create_invitation(w,'owner2@example.invalid','owner',interval '7 days');
 exception when raise_exception then
  if sqlerrm<>'INVALID_ROLE' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'OWNER_INVITATION_ALLOWED'; end if;
 rejected:=false;
 begin
  perform public.envax_change_member_role(w,current_setting('test.invitee')::uuid,'owner');
 exception when raise_exception then
  if sqlerrm<>'INVALID_ROLE' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'OWNER_ROLE_ASSIGNMENT_ALLOWED'; end if;

 select i.invitation_id,i.invitation_token into admin_invitation,admin_token
 from public.envax_create_invitation(w,'envax-pending-admin-test@example.invalid','admin',interval '7 days') i;

 -- Admins can manage ordinary roles only; they cannot create/administer another admin.
 perform set_config('request.jwt.claim.sub',current_setting('test.admin_target'),true);
 rejected:=false;
 begin
  perform public.envax_create_invitation(w,'new-admin@example.invalid','admin',interval '7 days');
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'ADMIN_GRANTED_ADMIN'; end if;
 rejected:=false;
 begin
  perform public.envax_change_member_role(w,current_setting('test.owner')::uuid,'cashier');
 exception when raise_exception then
  if sqlerrm<>'OWNER_IMMUTABLE' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'ADMIN_CHANGED_OWNER'; end if;
 rejected:=false;
 begin
  perform public.envax_revoke_invitation(w,admin_invitation);
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'ADMIN_REVOKED_ADMIN_INVITATION'; end if;

 -- Personal spaces stay private; membership and invitation changes are audited.
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 rejected:=false;
 begin
  perform public.envax_create_invitation(personal_workspace,'private@example.invalid','cashier',interval '7 days');
 exception when raise_exception then
  if sqlerrm<>'PERSONAL_PRIVATE' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'PERSONAL_WORKSPACE_INVITATION_ALLOWED'; end if;

 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_revoke_invitation(w,admin_invitation);
 perform set_config('request.jwt.claim.sub',current_setting('test.pending_admin'),true);
 rejected:=false;
 begin
  perform public.envax_accept_invitation(admin_invitation,admin_token);
 exception when raise_exception then
  if sqlerrm<>'INVITATION_NOT_PENDING' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'REVOKED_INVITATION_ACCEPTED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 select i.invitation_id,i.invitation_token into invitation_id,token
 from public.envax_create_invitation(w,'envax-expiring-test@example.invalid','cashier',interval '1 microsecond') i;
 perform pg_sleep(0.01);
 perform set_config('request.jwt.claim.sub',current_setting('test.expiring'),true);
 rejected:=false;
 begin
  perform public.envax_accept_invitation(invitation_id,token);
 exception when raise_exception then
  if sqlerrm<>'INVITATION_NOT_PENDING' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'EXPIRED_INVITATION_ACCEPTED'; end if;
 -- Promote a non-owner to admin, then ensure an admin cannot edit another admin.
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_change_member_role(w,current_setting('test.invitee')::uuid,'admin');
 perform set_config('request.jwt.claim.sub',current_setting('test.admin'),true);
 rejected:=false;
 begin
  perform public.envax_change_member_role(w,current_setting('test.invitee')::uuid,'seller');
 exception when raise_exception then
  if sqlerrm<>'FORBIDDEN' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'ADMIN_CHANGED_ADMIN'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 perform public.envax_change_member_role(w,current_setting('test.invitee')::uuid,'seller');
 if (select m.role from envax.member m where m.workspace_id=w and m.user_id=current_setting('test.invitee')::uuid)<>'seller' then
  raise exception 'MEMBER_ROLE_CHANGE_FAILED';
 end if;
 perform public.envax_revoke_member(w,current_setting('test.invitee')::uuid);
 if (select m.active from envax.member m where m.workspace_id=w and m.user_id=current_setting('test.invitee')::uuid) then
  raise exception 'MEMBER_REVOCATION_FAILED';
 end if;
 select count(*) into audit_count from envax.audit_event e where e.workspace_id=w
  and e.action in ('invitation.created','invitation.accepted','member.role_changed','member.revoked');
 if audit_count<6 then raise exception 'ACCESS_AUDIT_EVENTS_MISSING'; end if;

 -- Owner membership cannot be demoted or revoked, including via legacy RPC.
 rejected:=false;
 begin
  perform public.envax_revoke_member(w,current_setting('test.owner')::uuid);
 exception when raise_exception then
  if sqlerrm<>'OWNER_IMMUTABLE' then raise; end if;
  rejected:=true;
 end;
 if not rejected then raise exception 'OWNER_REVOCATION_ALLOWED'; end if;
end $$;

rollback;
