create function public.story_exclusions(p_family_id uuid,p_record_id uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m tw_private.members:=tw_private.parent(p_family_id);
begin
 return (select coalesce(jsonb_agg(to_jsonb(e)),'[]') from (select v.user_id,bool_or(x.excluded_by=m.id) as mine from tw_private.exclusions x join tw_private.records r on r.id=x.record_id join tw_private.members v on v.id=x.member_id and v.ended_at is null where r.family_id=p_family_id and r.id=p_record_id group by v.user_id) e);
end $$;
create table tw_private.release_settings(singleton boolean primary key default true check(singleton),public_creation boolean not null default false,replacement_reviews boolean not null default false);
insert into tw_private.release_settings(singleton) values(true);
create table tw_private.creation_history(user_id uuid not null references auth.users on delete cascade,family_id uuid not null,created_at timestamptz not null default now());
create table tw_private.recovery_requests(
 id uuid primary key default gen_random_uuid(),family_id uuid not null references tw_private.families on delete cascade,
 requester uuid not null references tw_private.members on delete cascade,status text not null default 'pending',
 created_at timestamptz not null default now(),reviewed_at timestamptz,operator_ref text,case_ref text
);
create unique index one_pending_recovery on tw_private.recovery_requests(family_id) where status='pending';
create or replace function public.create_family(p_name text,p_time_zone text,p_display_name text) returns uuid language plpgsql security definer set search_path='' as $$
declare fid uuid; caller uuid:=tw_private.actor();
begin
 perform pg_advisory_xact_lock(hashtextextended(caller::text,0));
 update tw_private.pilot_organizers set consumed=true where user_id=caller and not consumed;
 if not found then
   if not (select public_creation from tw_private.release_settings) or not coalesce(auth.jwt()->'app_metadata'->'providers' ? 'apple',false) then raise exception 'Family creation requires an unused pilot invitation' using errcode='42501'; end if;
   if exists(select 1 from tw_private.creation_history where user_id=caller and created_at>now()-interval '30 days') then raise exception 'Family creation limit reached'; end if;
 end if;
 if not exists(select 1 from pg_catalog.pg_timezone_names where name=p_time_zone) then raise exception 'Unknown time zone'; end if;
 insert into tw_private.families(name,time_zone) values(trim(p_name),p_time_zone) returning id into fid;
 insert into tw_private.members(family_id,user_id,role,display_name) values(fid,caller,'parent',trim(p_display_name));
 insert into tw_private.creation_history(user_id,family_id) values(caller,fid);return fid;
end $$;
create function public.parent_recovery_status(p_family_id uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m tw_private.members:=tw_private.parent(p_family_id); state text;
begin
 select status into state from tw_private.recovery_requests where family_id=p_family_id order by created_at desc limit 1;
 return jsonb_build_object('status',case when not (select replacement_reviews from tw_private.release_settings) then 'unavailable'
   when state is not null then state when (select parent_departed from tw_private.families where id=p_family_id) then 'available' else 'unavailable' end);
end $$;
create function public.request_parent_recovery(p_family_id uuid) returns uuid language plpgsql security definer set search_path='' as $$
declare m tw_private.members; req uuid;
begin
 perform 1 from tw_private.families where id=p_family_id for update; m:=tw_private.parent(p_family_id);
 if not (select replacement_reviews from tw_private.release_settings) or not (select parent_departed from tw_private.families where id=p_family_id) or (select count(*) from tw_private.members where family_id=p_family_id and role='parent' and ended_at is null)<>1 then raise exception 'Recovery unavailable'; end if;
 insert into tw_private.recovery_requests(family_id,requester) values(p_family_id,m.id) on conflict (family_id) where status='pending' do update set requester=excluded.requester returning id into req; return req;
end $$;
create function public.decide_parent_recovery(p_request uuid,p_approve boolean,p_operator_ref text,p_case_ref text) returns void language plpgsql security definer set search_path='' as $$
declare r tw_private.recovery_requests;
begin
 if not (select replacement_reviews from tw_private.release_settings) or nullif(trim(p_operator_ref),'') is null or nullif(trim(p_case_ref),'') is null or p_approve is null then raise exception 'Verified review case required'; end if;
 perform 1 from tw_private.families where id=(select family_id from tw_private.recovery_requests where id=p_request) for update;
 select * into strict r from tw_private.recovery_requests where id=p_request and status='pending' for update;
 if not exists(select 1 from tw_private.members where id=r.requester and role='parent' and ended_at is null) or (select count(*) from tw_private.members where family_id=r.family_id and role='parent' and ended_at is null)<>1 then raise exception 'Request no longer valid'; end if;
 update tw_private.recovery_requests set status=case when p_approve then 'approved' else 'declined' end,reviewed_at=now(),operator_ref=p_operator_ref,case_ref=p_case_ref where id=r.id;
 if p_approve then update tw_private.families set parent_departed=false where id=r.family_id; end if;
end $$;
-- Recovery only adopts a calendar that still carries this connector's opaque description, verified with the provider.
create function public.google_recovery_info(p_user uuid,p_family uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('id',l.id,'token',l.token,'generation',l.generation) from tw_private.google_links l where family_id=p_family and user_id=p_user and state='recovery' and calendar_id is null and create_started and exists(select 1 from tw_private.members m where m.user_id=p_user and m.family_id=p_family and m.ended_at is null and m.role='parent')
$$;
create function public.google_recovered(p_id uuid,p_generation bigint,p_calendar_id text) returns void language plpgsql security definer set search_path='' as $$
begin
 update tw_private.google_links set calendar_id=p_calendar_id,state='connected',due_at=now() where id=p_id and state='recovery' and generation=p_generation and calendar_id is null;
 if not found then raise exception 'Connection changed'; end if;
end $$;
create function public.google_cancel_authorization(p_id uuid,p_generation bigint) returns void language plpgsql security definer set search_path='' as $$
begin
 delete from tw_private.google_links where id=p_id and generation=p_generation and state='authorizing' and state_hash is null and token is null;
 update tw_private.google_links set state='reconnect' where id=p_id and generation=p_generation and state='authorizing' and state_hash is null;
end $$;
alter table tw_private.release_settings enable row level security;
alter table tw_private.creation_history enable row level security;
alter table tw_private.recovery_requests enable row level security;
revoke all on all tables in schema tw_private from public,anon,authenticated;
revoke all on all functions in schema tw_private from public,anon,authenticated;
grant execute on function tw_private.can_upload(text),tw_private.can_download(text) to authenticated;
revoke all on function public.story_exclusions(uuid,uuid),public.parent_recovery_status(uuid),public.request_parent_recovery(uuid),public.decide_parent_recovery(uuid,boolean,text,text),public.google_recovery_info(uuid,uuid),public.google_recovered(uuid,bigint,text),public.google_cancel_authorization(uuid,bigint) from public,anon,authenticated;
grant execute on function public.story_exclusions(uuid,uuid),public.parent_recovery_status(uuid),public.request_parent_recovery(uuid) to authenticated;
grant execute on function public.decide_parent_recovery(uuid,boolean,text,text),public.google_recovery_info(uuid,uuid),public.google_recovered(uuid,bigint,text),public.google_cancel_authorization(uuid,bigint) to service_role;
