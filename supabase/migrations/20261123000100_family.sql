create extension if not exists pgcrypto with schema extensions;
-- Private tables have no PostgREST surface. Every user command below derives identity from auth.uid().
create schema tw_private;
revoke all on schema tw_private from public, anon, authenticated;
alter default privileges in schema tw_private revoke execute on functions from public;
create table tw_private.pilot_organizers (
    user_id uuid primary key references auth.users on delete cascade,
    consumed boolean not null default false
);
create table tw_private.families (
    id uuid primary key default gen_random_uuid(),
    name text not null check (length(trim(name)) between 1 and 100),
    time_zone text not null,
    parent_departed boolean not null default false,
    schedule_revision integer not null default 0
);
create table tw_private.members (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references tw_private.families on delete cascade,
    user_id uuid not null references auth.users on delete cascade,
    role text not null check (role in ('parent','viewer','contributor')),
    display_name text not null check (length(trim(display_name)) between 1 and 100),
    joined_at timestamptz not null default now(),
    ended_at timestamptz
);
create unique index active_members on tw_private.members(family_id,user_id) where ended_at is null;
create index member_families on tw_private.members(user_id,family_id) where ended_at is null;
create table tw_private.invites (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references tw_private.families on delete cascade,
    issuer uuid not null references tw_private.members on delete cascade,
    digest bytea not null unique,
    role text not null check(role in ('parent','viewer','contributor')),
    expires_at timestamptz not null default now() + interval '24 hours',
    claimed_by uuid references auth.users on delete cascade,
    display_name text, phrase text, status text not null default 'open'
        check(status in ('open','pending','approved','declined','cancelled')),
    created_at timestamptz not null default now()
);
create table tw_private.redeem_attempts (user_id uuid primary key references auth.users on delete cascade, since timestamptz not null, attempts integer not null);
create function tw_private.actor() returns uuid language plpgsql stable set search_path = '' as $$
declare caller uuid := auth.uid();
begin
    if caller is null then raise exception 'Sign in required' using errcode='42501'; end if;
    return caller;
end $$;
create function tw_private.member(fid uuid) returns tw_private.members language plpgsql stable set search_path = '' as $$
declare m tw_private.members;
begin
    select * into strict m from tw_private.members where family_id=fid and user_id=tw_private.actor() and ended_at is null;
    return m;
exception when no_data_found then raise exception 'No active membership' using errcode='42501';
end $$;
create function tw_private.parent(fid uuid) returns tw_private.members language plpgsql stable set search_path = '' as $$
declare m tw_private.members := tw_private.member(fid);
begin
    if m.role <> 'parent' then raise exception 'Parent permission required' using errcode='42501'; end if;
    return m;
end $$;
create view tw_private.member_details as
 select m.family_id,m.user_id,m.id as member_id,m.role,m.display_name,f.name as family_name,f.time_zone
 from tw_private.members m join tw_private.families f on f.id=m.family_id where m.ended_at is null;
create function public.get_memberships() returns jsonb language sql stable security definer set search_path = '' as $$
 select coalesce(jsonb_agg(to_jsonb(m) order by m.family_name,m.family_id),'[]') from tw_private.member_details m where user_id=tw_private.actor()
$$;
create function public.family_members(p_family_id uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    perform tw_private.parent(p_family_id);
    return (select coalesce(jsonb_agg(to_jsonb(m) order by m.display_name,m.member_id),'[]') from tw_private.member_details m where family_id=p_family_id);
end $$;
create function public.create_family(p_name text,p_time_zone text,p_display_name text) returns uuid language plpgsql security definer set search_path = '' as $$
declare fid uuid;
begin
    update tw_private.pilot_organizers set consumed=true where user_id=tw_private.actor() and not consumed;
    if not found then raise exception 'Family creation requires an unused pilot organizer invitation' using errcode='42501'; end if;
    if not exists(select 1 from pg_catalog.pg_timezone_names where name=p_time_zone) then raise exception 'Unknown time zone'; end if;
    insert into tw_private.families(name,time_zone) values(trim(p_name),p_time_zone) returning id into fid;
    insert into tw_private.members(family_id,user_id,role,display_name) values(fid,tw_private.actor(),'parent',trim(p_display_name));
    return fid;
end $$;
-- Keep the digest key private even from holders of a backup limited to exposed application tables.
create table tw_private.invite_secret (singleton boolean primary key default true check(singleton), secret bytea not null);
insert into tw_private.invite_secret(secret) values(extensions.gen_random_bytes(32));
create function tw_private.code_digest(code text) returns bytea language sql stable set search_path = '' as $$
 select extensions.hmac(convert_to(upper(trim(code)),'UTF8'),secret,'sha256') from tw_private.invite_secret
$$;
create function public.issue_invite(p_family_id uuid,p_role text) returns text language plpgsql security definer set search_path = '' as $$
declare issuer tw_private.members; code text := ''; random_bytes bytea := extensions.gen_random_bytes(12); i integer;
begin
    perform 1 from tw_private.families where id=p_family_id for update;
    issuer := tw_private.parent(p_family_id);
    if p_role is null or p_role not in ('parent','viewer','contributor') then raise exception 'Invalid role'; end if;
    if p_role='parent' and ((select parent_departed from tw_private.families where id=p_family_id)
        or (select count(*) from tw_private.members where family_id=p_family_id and ended_at is null and role='parent')>=2)
        then raise exception 'Parent seats unavailable'; end if;
    if (select count(*) from tw_private.invites where tw_private.invites.issuer=issuer.id and created_at>now()-interval '1 hour') >= 20 then raise exception 'Invite limit reached'; end if;
    for i in 0..11 loop code := code || substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789',1+get_byte(random_bytes,i)%32,1); end loop;
    insert into tw_private.invites(family_id,issuer,digest,role) values(p_family_id,issuer.id,tw_private.code_digest(code),p_role);
    return code;
end $$;
create function tw_private.request_json(i tw_private.invites) returns jsonb language sql stable set search_path = '' as $$
 select jsonb_build_object('id',i.id,'role',i.role,'display_name',i.display_name,'phrase',i.phrase,
    'status',case when i.expires_at <= now() and i.status in ('open','pending') then 'expired' else i.status end)
$$;
create function public.claim_invite(p_code text,p_display_name text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare caller uuid := tw_private.actor(); i tw_private.invites; n integer;
begin
    insert into tw_private.redeem_attempts as a values(caller,now(),1) on conflict(user_id) do update
        set since=case when a.since < now()-interval '1 hour' then now() else a.since end,
            attempts=case when a.since < now()-interval '1 hour' then 1 else a.attempts+1 end returning attempts into n;
    -- Return a normal, empty result so failed attempts commit their rate-limit counter.
    if n>20 or p_code is null or length(trim(p_display_name)) not between 1 and 100 or p_display_name is null then return null; end if;
    select * into i from tw_private.invites where digest=tw_private.code_digest(p_code) and expires_at>now() for update;
    if not found then return null; end if;
    if i.status='pending' and i.claimed_by=caller then return tw_private.request_json(i); end if;
    if i.status<>'open' or exists(select 1 from tw_private.members where family_id=i.family_id and user_id=caller and ended_at is null)
        or not exists(select 1 from tw_private.members where id=i.issuer and ended_at is null) then return null; end if;
    update tw_private.invites set claimed_by=caller, display_name=trim(p_display_name),
        phrase=upper(substr(encode(extensions.gen_random_bytes(5),'hex'),1,8)),status='pending'
        where id=i.id returning * into i;
    return tw_private.request_json(i);
end $$;
create function public.list_invites(p_family_id uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    perform tw_private.parent(p_family_id);
    return (select coalesce(jsonb_agg(tw_private.request_json(i) order by created_at desc),'[]') from tw_private.invites i where family_id=p_family_id and status in ('open','pending') and expires_at>now());
end $$;
create function public.list_my_requests() returns jsonb language sql stable security definer set search_path = '' as $$
 select coalesce(jsonb_agg(tw_private.request_json(i) order by created_at desc),'[]') from tw_private.invites i where claimed_by=tw_private.actor()
$$;
create function public.decide_invite(p_id uuid,p_approve boolean) returns void language plpgsql security definer set search_path = '' as $$
declare i tw_private.invites; f tw_private.families; caller tw_private.members;
begin
    select * into strict f from tw_private.families where id=(select family_id from tw_private.invites where id=p_id) for update;
    caller := tw_private.parent(f.id);
    select * into strict i from tw_private.invites where id=p_id for update;
    if p_approve is null then raise exception 'Decision required'; end if;
    if not p_approve and i.status in ('open','pending') then
        update tw_private.invites set status=case when i.status='open' then 'cancelled' else 'declined' end where id=p_id; return;
    end if;
    if p_approve and i.status='approved' then return; end if;
    if i.status<>'pending' or i.expires_at<=now() then raise exception 'Invitation unavailable'; end if;
    if i.role='parent' and (f.parent_departed or i.issuer<>caller.id or (select count(*) from tw_private.members where family_id=f.id and role='parent' and ended_at is null)>=2) then raise exception 'Parent seat unavailable'; end if;
    insert into tw_private.members(family_id,user_id,role,display_name) values(f.id,i.claimed_by,i.role,i.display_name);
    update tw_private.invites set status='approved' where id=i.id;
end $$;
create function public.revoke_member(p_family_id uuid,p_user_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
    perform 1 from tw_private.families where id=p_family_id for update;
    perform tw_private.parent(p_family_id);
    update tw_private.members set ended_at=now() where family_id=p_family_id and user_id=p_user_id and role<>'parent' and ended_at is null;
    if not found then raise exception 'Only active guests can be removed'; end if;
end $$;
create function public.leave_family(p_family_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare m tw_private.members;
begin
    perform 1 from tw_private.families where id=p_family_id for update;
    m := tw_private.member(p_family_id);
    update tw_private.members set ended_at=now() where id=m.id;
    update tw_private.invites set status='cancelled' where issuer=m.id and status in ('open','pending');
    if m.role='parent' then
        update tw_private.families set parent_departed=true where id=p_family_id;
        if not exists(select 1 from tw_private.members where family_id=p_family_id and role='parent' and ended_at is null) then
            update tw_private.members set ended_at=now() where family_id=p_family_id and ended_at is null;
        end if;
    end if;
end $$;
do $$ declare fn regprocedure; begin
 for fn in select oid::regprocedure from pg_proc where pronamespace='public'::regnamespace and proname in ('get_memberships','family_members','create_family','issue_invite','claim_invite','list_invites','list_my_requests','decide_invite','revoke_member','leave_family') loop
    execute format('revoke all on function %s from public,anon,authenticated',fn);
    execute format('grant execute on function %s to authenticated',fn);
 end loop;
end $$;
