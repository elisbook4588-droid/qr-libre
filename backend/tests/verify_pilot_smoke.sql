-- Disposable database only; no actual funds or bank notification involved.
\set ON_ERROR_STOP on
begin;
select set_config('request.jwt.claim.sub', :'owner_id', true);
select set_config('test.owner', :'owner_id', true);
select set_config('test.cashier', :'cashier_id', true);
select set_config('test.outsider', :'outsider_id', true);
create function pg_temp.verify_invite(w uuid,u uuid) returns void
language plpgsql security definer set search_path='' as $$
declare inv uuid; secret text; email text;
begin
 select a.email into email from auth.users a where a.id=u;
 select i.invitation_id,i.invitation_token into inv,secret from public.envax_create_invitation(w,email,'cashier') i;
 perform set_config('request.jwt.claim.sub',u::text,true);
 perform public.envax_accept_invitation(inv,secret);
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
end $$;
set local role authenticated;
do $$
declare w uuid; bank uuid; dev uuid; c uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid(); c3 uuid:=gen_random_uuid(); cand uuid; token text:=repeat('7',64); rejected boolean; n bigint;
 -- Synthetic PNG prefixes exercise transport only, not image decoding.
 p1 text:=encode(decode('89504e470d0a1a0a01','hex'),'base64');
 p2 text:=encode(decode('89504e470d0a1a0a02','hex'),'base64');
 p3 text:=encode(decode('89504e470d0a1a0a03','hex'),'base64');
begin
 w:=public.envax_create_workspace('Verify pilot smoke','business');
 bank:=public.envax_create_account(w,'Nequi test','wallet');
 select d.device_id into dev from public.envax_register_device(w,'Test receiver',token,gen_random_uuid()) d;
 perform public.envax_verify_bind(w,bank,dev,'nequi');
 perform pg_temp.verify_invite(w,current_setting('test.cashier')::uuid);
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 if public.envax_verify_submit(w,c,bank,18500000,'A7-12540','image/png',p1)<>c then raise exception 'SUBMIT_FAILED'; end if;
 if public.envax_verify_submit(w,c,bank,18500000,'A7-12540','image/png',p1)<>c then raise exception 'RETRY_FAILED'; end if;
 if (select v.match_count from public.envax_verify_list(w) v where v.claim_id=c)<>0 then raise exception 'FALSE_MATCH'; end if;
 rejected:=false;
 begin perform public.envax_verify_decide(w,c,null,true); exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; rejected:=true; end;
 if not rejected then raise exception 'EMPLOYEE_ACCEPTED'; end if;
 select o.candidate_id into cand from public.envax_ingest_notification(dev,token,'Nequi','com.nequi.MobileApp',clock_timestamp(),18500000,'COP',null,repeat('8',64),gen_random_uuid()) o;
 if cand is null then raise exception 'INGEST_FAILED'; end if;
 if (select v.match_count from public.envax_verify_list(w) v where v.claim_id=c)<>1 then raise exception 'DELAYED_MATCH_FAILED'; end if;
 if (select v.suggested_candidate from public.envax_verify_list(w) v where v.claim_id=c) is not null then raise exception 'CANDIDATE_LEAK'; end if;
 perform public.envax_verify_submit(w,c2,bank,18500000,'A7-12541','image/png',p2);
 perform set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
 rejected:=false;
 begin perform public.envax_verify_decide(w,c,cand,true); exception when raise_exception then if sqlerrm<>'MATCH_NOT_UNIQUE' then raise; end if; rejected:=true; end;
 if not rejected then raise exception 'AMBIGUITY_ALLOWED'; end if;
 perform public.envax_verify_decide(w,c2,null,false);
 if not exists(select 1 from public.envax_verify_photo(w,c) x where x.photo=p1) then raise exception 'PHOTO_NOT_FOUND'; end if;
 perform public.envax_verify_decide(w,c,cand,true);
 perform public.envax_verify_decide(w,c,cand,true);
 if (select v.status from public.envax_verify_list(w) v where v.claim_id=c)<>'confirmed' then raise exception 'CONFIRM_FAILED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.cashier'),true);
 perform public.envax_verify_submit(w,c3,bank,18500000,'A7-12542','image/png',p3);
 if (select v.match_count from public.envax_verify_list(w) v where v.claim_id=c3)<>0 then raise exception 'REUSE_ALLOWED'; end if;
 perform set_config('request.jwt.claim.sub',current_setting('test.outsider'),true);
 rejected:=false;
 begin perform public.envax_verify_photo(w,c); exception when raise_exception then if sqlerrm<>'FORBIDDEN' then raise; end if; rejected:=true; end;
 if not rejected then raise exception 'PHOTO_LEAK'; end if;
end $$;
rollback;
