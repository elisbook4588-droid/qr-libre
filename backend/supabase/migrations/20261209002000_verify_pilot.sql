-- Private pilot: receipt request -> unique observed bank notice -> owner decision.
begin;
create table envax.verify_receiver (
 workspace_id uuid not null, account_id uuid not null, device_id uuid not null, provider text not null,
 created_at timestamptz not null default clock_timestamp(),
 primary key(workspace_id,account_id), unique(workspace_id,device_id,provider),
 foreign key(workspace_id,account_id) references envax.account(workspace_id,id),
 foreign key(workspace_id,device_id) references envax.authorized_device(workspace_id,id)
);
create table envax.verify_claim (
 workspace_id uuid not null, id uuid not null, account_id uuid not null,
 submitted_by uuid not null references auth.users(id), amount_minor bigint not null check(amount_minor>0),
 invoice_ref text not null check(invoice_ref ~ '^A[278][- ]?[0-9]{1,30}$'),
 photo bytea not null check(octet_length(photo) between 4 and 2097152),
 mime text not null check(mime in ('image/jpeg','image/png')),
 photo_hash text not null, created_at timestamptz not null default clock_timestamp(),
 status text not null default 'pending' check(status in ('pending','confirmed','rejected')),
 candidate_id uuid, reviewed_by uuid references auth.users(id), reviewed_at timestamptz,
 primary key(workspace_id,id), unique(workspace_id,candidate_id),
 foreign key(workspace_id,account_id) references envax.verify_receiver(workspace_id,account_id),
 foreign key(workspace_id,candidate_id) references envax.payment_candidate(workspace_id,id)
);
create unique index verify_claim_photo_unique on envax.verify_claim(workspace_id,photo_hash);
create index verify_claim_pending on envax.verify_claim(workspace_id,account_id,amount_minor,created_at) where status='pending';
alter table envax.verify_receiver enable row level security;
alter table envax.verify_claim enable row level security;
revoke all on envax.verify_receiver,envax.verify_claim from public,anon,authenticated;

create function public.envax_verify_bind(p_workspace uuid,p_account uuid,p_device uuid,p_provider text) returns void
language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin'),false) then raise exception 'FORBIDDEN'; end if;
 if p_provider is null or p_provider not in ('nequi','bancolombia','daviplata') then raise exception 'INVALID_PROVIDER'; end if;
 if not exists(select 1 from envax.account a where a.workspace_id=p_workspace and a.id=p_account and a.active and a.kind in ('bank','wallet') and a.currency='COP')
 or not exists(select 1 from envax.authorized_device d where d.workspace_id=p_workspace and d.id=p_device and d.active) then raise exception 'INVALID_RECEIVER'; end if;
 insert into envax.verify_receiver(workspace_id,account_id,device_id,provider) values(p_workspace,p_account,p_device,p_provider)
 on conflict(workspace_id,account_id) do nothing;
 if not exists(select 1 from envax.verify_receiver r where r.workspace_id=p_workspace and r.account_id=p_account and r.device_id=p_device and r.provider=p_provider) then raise exception 'RECEIVER_ALREADY_BOUND'; end if;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'verify.receiver_bound',p_account);
end $$;
create function public.envax_verify_receivers(p_workspace uuid)
returns table(account_id uuid,label text,provider text,device_id uuid,active boolean)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier','seller','collector'),false) then raise exception 'FORBIDDEN'; end if;
 return query select a.id,a.label,r.provider,case when envax.role_in(p_workspace) in ('owner','admin') then r.device_id else null end,a.active and d.active
 from envax.verify_receiver r join envax.account a on (a.workspace_id,a.id)=(r.workspace_id,r.account_id)
 join envax.authorized_device d on (d.workspace_id,d.id)=(r.workspace_id,r.device_id)
 where r.workspace_id=p_workspace order by a.label;
end $$;
create function public.envax_verify_submit(p_workspace uuid,p_id uuid,p_account uuid,p_amount bigint,p_invoice text,p_mime text,p_photo text)
returns uuid language plpgsql security definer set search_path='' as $$
declare bytes bytea; h text; old envax.verify_claim%rowtype; invoice text:=upper(trim(p_invoice));
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier','seller','collector'),false) then raise exception 'FORBIDDEN'; end if;
 if p_id is null or p_amount is null or p_amount<=0 or invoice is null or invoice !~ '^A[278][- ]?[0-9]{1,30}$'
 or p_mime is null or p_mime not in ('image/jpeg','image/png') or p_photo is null or length(p_photo)>2796204 then raise exception 'INVALID_CLAIM'; end if;
 bytes:=decode(p_photo,'base64');
 if octet_length(bytes) not between 4 and 2097152 or
 (p_mime='image/jpeg' and substring(bytes from 1 for 3)<>decode('ffd8ff','hex')) or
 (p_mime='image/png' and substring(bytes from 1 for 8)<>decode('89504e470d0a1a0a','hex')) then raise exception 'INVALID_PHOTO'; end if;
 h:=encode(extensions.digest(bytes,'sha256'),'hex');
 perform 1 from envax.workspace where id=p_workspace for update;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier','seller','collector'),false) then raise exception 'FORBIDDEN'; end if;
 select * into old from envax.verify_claim where workspace_id=p_workspace and id=p_id;
 if found then
  if (old.submitted_by,old.account_id,old.amount_minor,old.invoice_ref,old.mime,old.photo_hash) is distinct from (auth.uid(),p_account,p_amount,invoice,p_mime,h) then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
  return p_id;
 end if;
 if not exists(select 1 from envax.verify_receiver r join envax.account a on (a.workspace_id,a.id)=(r.workspace_id,r.account_id) join envax.authorized_device d on (d.workspace_id,d.id)=(r.workspace_id,r.device_id) where r.workspace_id=p_workspace and r.account_id=p_account and a.active and d.active) then raise exception 'INVALID_RECEIVER'; end if;
 if exists(select 1 from envax.verify_claim where workspace_id=p_workspace and photo_hash=h) then raise exception 'DUPLICATE_PHOTO'; end if;
 insert into envax.verify_claim(workspace_id,id,account_id,submitted_by,amount_minor,invoice_ref,photo,mime,photo_hash) values(p_workspace,p_id,p_account,auth.uid(),p_amount,invoice,bytes,p_mime,h);
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),'verify.claim_submitted',p_id);
 return p_id;
end $$;
-- The time window is a pilot rule, not proof of settlement. No fuzzy amount match.
create function envax.verify_matches(p_workspace uuid,p_claim uuid) returns table(candidate_id uuid,observed_at timestamptz)
language sql stable security definer set search_path='' as $$
 select pc.id,n.observed_at from envax.verify_claim c
 join envax.verify_receiver r on (r.workspace_id,r.account_id)=(c.workspace_id,c.account_id)
 join envax.notification_observation n on n.workspace_id=r.workspace_id and n.device_id=r.device_id and lower(n.provider)=r.provider
 join envax.payment_candidate pc on pc.workspace_id=n.workspace_id and pc.observation_id=n.id
 where c.workspace_id=p_workspace and c.id=p_claim and c.status='pending'
 and pc.direction='in' and pc.currency='COP' and pc.amount_minor=c.amount_minor and pc.status='pending'
 and n.observed_at>=r.created_at and n.observed_at between c.created_at-interval '30 minutes' and c.created_at+interval '30 minutes'
 and n.created_at<=clock_timestamp()
 and not exists(select 1 from envax.reconciliation x where x.workspace_id=c.workspace_id and x.candidate_id=pc.id)
 and not exists(select 1 from envax.verify_claim x where x.workspace_id=c.workspace_id and x.candidate_id=pc.id)
$$;
revoke all on function envax.verify_matches(uuid,uuid) from public,anon,authenticated;
create function public.envax_verify_list(p_workspace uuid)
returns table(claim_id uuid,account_id uuid,invoice_ref text,amount_minor text,created_at timestamptz,status text,match_count bigint,suggested_candidate uuid)
language plpgsql stable security definer set search_path='' as $$
declare elevated boolean;
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier','seller','collector'),false) then raise exception 'FORBIDDEN'; end if;
 elevated:=envax.role_in(p_workspace) in ('owner','admin','accountant');
 return query select c.id,c.account_id,c.invoice_ref,c.amount_minor::text,c.created_at,c.status,
 case when c.status='pending' then m.n else 0 end,
 case when elevated and m.n=1 and not exists(select 1 from envax.verify_claim other where other.workspace_id=c.workspace_id and other.id<>c.id and other.status='pending' and exists(select 1 from envax.verify_matches(p_workspace,other.id) x where x.candidate_id=m.cid)) then m.cid else null end
 from envax.verify_claim c cross join lateral (select count(*) n,(array_agg(x.candidate_id))[1] cid from envax.verify_matches(p_workspace,c.id) x) m
 where c.workspace_id=p_workspace and (elevated or c.submitted_by=auth.uid()) order by c.created_at desc limit 100;
end $$;
create function public.envax_verify_photo(p_workspace uuid,p_claim uuid) returns table(mime text,photo text)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant','cashier','seller','collector'),false) then raise exception 'FORBIDDEN'; end if;
 return query select c.mime,replace(encode(c.photo,'base64'),chr(10),'') from envax.verify_claim c where c.workspace_id=p_workspace and c.id=p_claim and (c.submitted_by=auth.uid() or envax.role_in(p_workspace) in ('owner','admin','accountant'));
end $$;
create function public.envax_verify_decide(p_workspace uuid,p_claim uuid,p_candidate uuid,p_accept boolean) returns void
language plpgsql security definer set search_path='' as $$
declare c envax.verify_claim%rowtype; n bigint;
begin
 if auth.uid() is null or not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant'),false) then raise exception 'FORBIDDEN'; end if;
 if p_accept is null then raise exception 'INVALID_DECISION'; end if;
 perform 1 from envax.workspace where id=p_workspace for update;
 if not coalesce(envax.role_in(p_workspace) in ('owner','admin','accountant'),false) then raise exception 'FORBIDDEN'; end if;
 select * into c from envax.verify_claim where workspace_id=p_workspace and id=p_claim for update;
 if not found then raise exception 'CLAIM_NOT_FOUND'; end if;
 if c.status<>'pending' then
  if c.reviewed_by=auth.uid() and ((p_accept and c.status='confirmed' and c.candidate_id=p_candidate) or (not p_accept and c.status='rejected' and p_candidate is null)) then return; end if;
  raise exception 'CLAIM_ALREADY_REVIEWED';
 end if;
 if p_accept then
  select count(*) into n from envax.verify_matches(p_workspace,p_claim);
  if n<>1 or p_candidate is null or not exists(select 1 from envax.verify_matches(p_workspace,p_claim) m where m.candidate_id=p_candidate)
  or exists(select 1 from envax.verify_claim other where other.workspace_id=p_workspace and other.id<>p_claim and other.status='pending' and exists(select 1 from envax.verify_matches(p_workspace,other.id) m where m.candidate_id=p_candidate)) then raise exception 'MATCH_NOT_UNIQUE'; end if;
  update envax.payment_candidate set status='reconciled' where workspace_id=p_workspace and id=p_candidate and status='pending';
  if not found then raise exception 'MATCH_NOT_UNIQUE'; end if;
 else
  if p_candidate is not null then raise exception 'INVALID_DECISION'; end if;
 end if;
 update envax.verify_claim set status=case when p_accept then 'confirmed' else 'rejected' end,candidate_id=p_candidate,reviewed_by=auth.uid(),reviewed_at=clock_timestamp() where workspace_id=p_workspace and id=p_claim;
 insert into envax.audit_event(workspace_id,actor_id,action,entity_id) values(p_workspace,auth.uid(),case when p_accept then 'verify.owner_confirmed' else 'verify.rejected' end,p_claim);
end $$;
revoke execute on function public.envax_verify_bind(uuid,uuid,uuid,text),public.envax_verify_receivers(uuid),public.envax_verify_submit(uuid,uuid,uuid,bigint,text,text,text),public.envax_verify_list(uuid),public.envax_verify_photo(uuid,uuid),public.envax_verify_decide(uuid,uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.envax_verify_bind(uuid,uuid,uuid,text),public.envax_verify_receivers(uuid),public.envax_verify_submit(uuid,uuid,uuid,bigint,text,text,text),public.envax_verify_list(uuid),public.envax_verify_photo(uuid,uuid),public.envax_verify_decide(uuid,uuid,uuid,boolean) to authenticated;
commit;
