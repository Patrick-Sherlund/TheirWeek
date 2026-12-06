-- A profile belongs to the signed-in adult across membership episodes. Only its current revision
-- is readable. The operation journal keeps immutable Storage keys until deletion is acknowledged.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values ('parent-avatars','parent-avatars',false,98304,array['image/jpeg']);

create table tw_private.parent_profiles (
    user_id uuid primary key references auth.users on delete cascade,
    avatar_revision uuid,
    has_avatar boolean not null default false
);
create table tw_private.avatar_operations (
    user_id uuid not null, operation_id uuid not null, family_id uuid not null,
    expected_revision uuid, revision uuid not null unique default gen_random_uuid(),
    bytes integer not null check (bytes between 0 and 98304),
    digest text,
    state text not null default 'reserved' check (state in ('reserved','published','retired')),
    updated_at timestamptz not null default now(),
    primary key (user_id,operation_id),
    check ((bytes=0 and digest is null) or (bytes>0 and digest is not null and digest ~ '^[a-f0-9]{64}$'))
);
create index avatar_cleanup on tw_private.avatar_operations(state,updated_at);
revoke all on tw_private.parent_profiles,tw_private.avatar_operations from public,anon,authenticated;

create or replace function public.family_members(p_family_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform tw_private.parent(p_family_id);
    return (select coalesce(jsonb_agg(to_jsonb(m) || jsonb_build_object(
        'avatar_revision',p.avatar_revision,'has_avatar',coalesce(p.has_avatar,false))
        order by m.display_name,m.member_id),'[]')
        from tw_private.member_details m left join tw_private.parent_profiles p
        on m.role='parent' and m.user_id=p.user_id where m.family_id=p_family_id);
end $$;

create function tw_private.can_read_avatar(object_name text) returns boolean language sql
stable security definer set search_path='' as $$
    select exists (select 1 from tw_private.members viewer
        join tw_private.members subject on subject.family_id=viewer.family_id
        join tw_private.parent_profiles p on p.user_id=subject.user_id
        where viewer.user_id=(select auth.uid()) and viewer.role='parent' and viewer.ended_at is null
        and subject.role='parent' and subject.ended_at is null and p.has_avatar
        and object_name=p.user_id::text || '/' || p.avatar_revision::text || '.jpg')
$$;
revoke all on function tw_private.can_read_avatar(text) from public,anon,authenticated;
grant execute on function tw_private.can_read_avatar(text) to authenticated;
create policy theirweek_parent_avatar on storage.objects for select to authenticated
using (bucket_id='parent-avatars' and storage.allow_only_operation('object.get_authenticated') and tw_private.can_read_avatar(name));

-- Both kinds of media reserve against the same operator-configured budget under its row lock.
create function tw_private.require_media_capacity(additional_bytes bigint) returns void
language plpgsql set search_path='' as $$
declare cap bigint; used bigint;
begin
    select byte_limit into strict cap from tw_private.capacity for update;
    select coalesce(sum(coalesce(actual_bytes,budget) + case when staged_removed then 0 else 3*6291456 end),0)
        into used from tw_private.assets;
    if used + (select coalesce(sum(bytes),0) from tw_private.avatar_operations) + additional_bytes > cap then
        raise exception 'Media storage budget reached';
    end if;
end $$;

create or replace function public.reserve_media(p_family uuid,p_asset uuid,p_bytes bigint) returns void language plpgsql security definer set search_path = '' as $$
declare m tw_private.members; existing tw_private.assets;
begin
    perform 1 from tw_private.capacity for update;
    m:=tw_private.member(p_family);
    if m.role='viewer' then raise exception 'Write denied' using errcode='42501'; end if;
    select * into existing from tw_private.assets where id=p_asset;
    if found then
        if existing.member_id=m.id and existing.budget=p_bytes and existing.state<>'deleting' then return; end if;
        raise exception 'Attachment unavailable';
    end if;
    perform tw_private.require_media_capacity(p_bytes + 3*6291456);
    insert into tw_private.assets(id,family_id,member_id,uploader,budget) values(p_asset,p_family,m.id,m.user_id,p_bytes);
end $$;

-- The trusted Edge Function passes the user ID from Auth, never from its request body.
create function public.prepare_parent_avatar(p_user uuid,p_family uuid,p_operation uuid,
    p_expected uuid,p_bytes integer,p_digest text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare profile tw_private.parent_profiles; op tw_private.avatar_operations;
begin
    perform 1 from tw_private.members where family_id=p_family and user_id=p_user and role='parent' and ended_at is null for share;
    if not found then raise exception 'Active parent required' using errcode='42501'; end if;
    insert into tw_private.parent_profiles(user_id) values(p_user) on conflict do nothing;
    select * into strict profile from tw_private.parent_profiles where user_id=p_user for update;
    select * into op from tw_private.avatar_operations where user_id=p_user and operation_id=p_operation;
    if found then
        if op.family_id<>p_family or op.expected_revision is distinct from p_expected or op.bytes<>p_bytes
            or op.digest is distinct from p_digest then raise exception 'Photo retry differs from first attempt'; end if;
        if op.state='published' and profile.avatar_revision=op.revision then
            return jsonb_build_object('avatar_revision',op.revision,'has_avatar',profile.has_avatar,'committed',true);
        end if;
        if op.state<>'reserved' or op.updated_at<now()-interval '24 hours' then raise exception 'Photo edit expired'; end if;
    end if;
    if profile.avatar_revision is distinct from p_expected then raise exception 'Profile photo changed'; end if;
    if op.revision is null then
        if p_bytes>0 then
            if (select count(*) from tw_private.avatar_operations where user_id=p_user and state='reserved') >= 8 then
                raise exception 'Too many unfinished photo edits';
            end if;
            perform tw_private.require_media_capacity(p_bytes);
        end if;
        insert into tw_private.avatar_operations(user_id,operation_id,family_id,expected_revision,bytes,digest)
            values(p_user,p_operation,p_family,p_expected,p_bytes,p_digest) returning * into op;
    end if;
    return jsonb_build_object('avatar_revision',op.revision,'has_avatar',op.bytes>0,'committed',false);
end $$;

create function public.publish_parent_avatar(p_user uuid,p_family uuid,p_operation uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare profile tw_private.parent_profiles; op tw_private.avatar_operations;
begin
    perform 1 from tw_private.members where family_id=p_family and user_id=p_user and role='parent' and ended_at is null for share;
    if not found then raise exception 'Active parent required' using errcode='42501'; end if;
    select * into strict profile from tw_private.parent_profiles where user_id=p_user for update;
    select * into strict op from tw_private.avatar_operations where user_id=p_user and family_id=p_family and operation_id=p_operation for update;
    if op.state='published' and profile.avatar_revision=op.revision then
        return jsonb_build_object('avatar_revision',op.revision,'has_avatar',profile.has_avatar);
    end if;
    if op.state<>'reserved' or op.updated_at<now()-interval '24 hours' or profile.avatar_revision is distinct from op.expected_revision then
        raise exception 'Profile photo changed';
    end if;
    -- Other replacements based on the previous photo can no longer be published.
    update tw_private.avatar_operations set state='retired',updated_at=now()
        where user_id=p_user and (revision=profile.avatar_revision or
            (state='reserved' and revision<>op.revision and expected_revision is not distinct from profile.avatar_revision));
    update tw_private.avatar_operations set state='published',updated_at=now() where revision=op.revision;
    update tw_private.parent_profiles set avatar_revision=op.revision, has_avatar=op.bytes>0 where user_id=p_user;
    insert into public.family_invalidations(recipient_id)
        select distinct viewer.user_id from tw_private.members viewer join tw_private.members subject using (family_id)
        where subject.user_id=p_user and subject.role='parent' and subject.ended_at is null
        and viewer.role='parent' and viewer.ended_at is null order by viewer.user_id;
    return jsonb_build_object('avatar_revision',op.revision,'has_avatar',op.bytes>0);
end $$;

create function tw_private.retire_profile_photos() returns trigger language plpgsql security definer set search_path='' as $$
begin
    update tw_private.avatar_operations set state='retired',updated_at=now() where user_id=old.user_id;
    return old;
end $$;
create trigger retire_parent_avatar after delete on tw_private.parent_profiles
for each row execute function tw_private.retire_profile_photos();

create function public.avatar_cleanup_jobs() returns jsonb language plpgsql security definer set search_path='' as $$
begin
    update tw_private.avatar_operations set state='retired',updated_at=now() where state='reserved' and updated_at<now()-interval '24 hours';
    -- Allow an in-flight upload time to complete. Retired keys are already denied to clients.
    return (select coalesce(jsonb_agg(to_jsonb(job)),'[]') from (select user_id,revision,bytes from tw_private.avatar_operations
        where state='retired' and updated_at<now()-interval '1 hour' order by updated_at limit 20) job);
end $$;
create function public.finish_avatar_cleanup(p_revision uuid) returns void language sql security definer set search_path='' as $$
    delete from tw_private.avatar_operations where revision=p_revision and state='retired'
$$;
revoke all on function tw_private.require_media_capacity(bigint),tw_private.retire_profile_photos(),
    public.prepare_parent_avatar(uuid,uuid,uuid,uuid,integer,text),public.publish_parent_avatar(uuid,uuid,uuid),
    public.avatar_cleanup_jobs(),public.finish_avatar_cleanup(uuid) from public,anon,authenticated;
grant execute on function public.prepare_parent_avatar(uuid,uuid,uuid,uuid,integer,text),public.publish_parent_avatar(uuid,uuid,uuid),
    public.avatar_cleanup_jobs(),public.finish_avatar_cleanup(uuid) to service_role;
