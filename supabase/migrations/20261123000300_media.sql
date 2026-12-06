insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
 values('media-staging','media-staging',false,6291456,array['image/jpeg']),('family-media','family-media',false,6291456,array['image/jpeg']);
create table tw_private.assets (
    id uuid primary key, family_id uuid not null, member_id uuid not null, uploader uuid not null,
    budget bigint not null check(budget between 1 and 6291456), actual_bytes bigint,
    state text not null default 'staging' check(state in ('staging','ready','attached','deleting')),
    record_id uuid unique references tw_private.records on delete set null,
    created_at timestamptz not null default now(), staged_removed boolean not null default false
);
-- Keep cleanup keys even after a family is deleted, until both buckets confirm removal.
create index media_cleanup on tw_private.assets(state,created_at);
create table tw_private.capacity(singleton boolean primary key default true check(singleton),byte_limit bigint not null);
insert into tw_private.capacity(byte_limit) values(900000000);
create function public.reserve_media(p_family uuid,p_asset uuid,p_bytes bigint) returns void language plpgsql security definer set search_path = '' as $$
declare m tw_private.members; existing tw_private.assets; cap bigint; used bigint;
begin
    select byte_limit into cap from tw_private.capacity for update;
    m:=tw_private.member(p_family);
    if m.role='viewer' then raise exception 'Write denied' using errcode='42501'; end if;
    select * into existing from tw_private.assets where id=p_asset;
    if found then
        if existing.member_id=m.id and existing.budget=p_bytes and existing.state<>'deleting' then return; end if;
        raise exception 'Attachment unavailable';
    end if;
    -- Staging can physically hold three objects at the bucket cap until trusted validation.
    select coalesce(sum(coalesce(actual_bytes,budget) + case when staged_removed then 0 else 3*6291456 end),0) into used from tw_private.assets;
    if used+p_bytes+3*6291456>cap then raise exception 'Media storage budget reached'; end if;
    insert into tw_private.assets(id,family_id,member_id,uploader,budget) values(p_asset,p_family,m.id,m.user_id,p_bytes);
end $$;
create function tw_private.media_path(a tw_private.assets,k text) returns boolean language sql immutable set search_path = '' as $$
 select k=any(array[a.family_id::text||'/'||a.id::text||'/thumb.jpg',a.family_id::text||'/'||a.id::text||'/preview.jpg',a.family_id::text||'/'||a.id::text||'/full.jpg'])
$$;
create function tw_private.can_upload(k text) returns boolean language sql stable security definer set search_path = '' as $$
 select exists(select 1 from tw_private.assets a join tw_private.members m on m.id=a.member_id where tw_private.media_path(a,k) and m.user_id=auth.uid() and m.ended_at is null and a.state='staging' and a.created_at>now()-interval '24 hours')
$$;
create function tw_private.can_download(k text) returns boolean language sql stable security definer set search_path = '' as $$
 select exists(select 1 from tw_private.assets a join tw_private.records r on r.id=a.record_id join tw_private.members m on m.family_id=r.family_id
    where a.state='attached' and tw_private.media_path(a,k) and m.user_id=auth.uid() and m.ended_at is null and tw_private.visible(r,m))
$$;
grant usage on schema tw_private to authenticated;
-- Private helpers otherwise inherit PostgreSQL defaults from the Supabase owner. Permit only the two policy predicates.
revoke all on all functions in schema tw_private from public,anon,authenticated;
revoke all on all tables in schema tw_private from public,anon,authenticated;
grant execute on function tw_private.can_upload(text),tw_private.can_download(text) to authenticated;
create policy theirweek_stage on storage.objects for insert to authenticated with check(bucket_id='media-staging' and tw_private.can_upload(name));
create policy theirweek_download on storage.objects for select to authenticated using(bucket_id='family-media' and storage.allow_only_operation('object.get_authenticated') and tw_private.can_download(name));
create function public.media_for_finalize(p_family uuid,p_asset uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare m tw_private.members:=tw_private.member(p_family); a tw_private.assets;
begin
    select * into strict a from tw_private.assets where id=p_asset and family_id=p_family and member_id=m.id and state<>'deleting';
    if a.state='staging' and a.created_at<=now()-interval '24 hours' then raise exception 'Upload expired'; end if;
    return jsonb_build_object('state',a.state,'bytes',a.budget);
end $$;
create function public.mark_media_ready(p_family uuid,p_asset uuid,p_uploader uuid,p_bytes bigint) returns void language plpgsql security definer set search_path = '' as $$
begin
    update tw_private.assets a set state='ready',actual_bytes=p_bytes where a.id=p_asset and a.family_id=p_family and a.uploader=p_uploader
      and a.state='staging' and p_bytes between 1 and a.budget and a.created_at>now()-interval '24 hours' and exists(select 1 from tw_private.members m where m.id=a.member_id and m.ended_at is null);
    if not found and not exists(select 1 from tw_private.assets where id=p_asset and uploader=p_uploader and state in ('ready','attached')) then raise exception 'Reservation unavailable'; end if;
end $$;
create function tw_private.bind_asset() returns trigger language plpgsql security definer set search_path = '' as $$
declare moved uuid;
begin
    if tg_op in ('UPDATE','DELETE') and old.payload->>'assetID' is not null then
        if tg_op='DELETE' or old.payload->>'assetID' is distinct from new.payload->>'assetID' then
            update tw_private.assets set state='deleting',record_id=null where record_id=old.id;
        end if;
    end if;
    if tg_op='DELETE' then return old; end if;
    if new.payload->>'assetID' is null or (tg_op='UPDATE' and new.payload->>'assetID'=old.payload->>'assetID') then return new; end if;
    if new.kind not in ('meal','school','story') then raise exception 'Attachments unsupported'; end if;
    moved:=(new.payload->>'assetID')::uuid;
    update tw_private.assets a set state='attached',record_id=new.id where a.id=moved and a.family_id=new.family_id and a.state='ready'
       and a.member_id=(tw_private.member(new.family_id)).id;
    if not found then raise exception 'Attachment unavailable'; end if;
    return new;
end $$;
create trigger attach_media after insert or update on tw_private.records for each row execute function tw_private.bind_asset();
create trigger unlink_media before delete on tw_private.records for each row execute function tw_private.bind_asset();
create function public.media_cleanup_jobs() returns jsonb language plpgsql security definer set search_path = '' as $$
begin
    update tw_private.assets set state='deleting' where state in ('staging','ready') and created_at<now()-interval '24 hours';
    return (select coalesce(jsonb_agg(to_jsonb(j)),'[]') from (select id,family_id,state from tw_private.assets where state='deleting' or (state in ('ready','attached') and not staged_removed) order by created_at limit 20) j);
end $$;
create function public.finish_media_cleanup(p_asset uuid,p_state text) returns void language plpgsql security definer set search_path = '' as $$
begin
    if p_state='deleting' then delete from tw_private.assets where id=p_asset and state='deleting';
    else update tw_private.assets set staged_removed=true where id=p_asset and state in ('ready','attached'); end if;
end $$;
revoke all on function public.reserve_media(uuid,uuid,bigint),public.media_for_finalize(uuid,uuid),public.mark_media_ready(uuid,uuid,uuid,bigint),public.media_cleanup_jobs(),public.finish_media_cleanup(uuid,text) from public,anon,authenticated;
grant execute on function public.reserve_media(uuid,uuid,bigint),public.media_for_finalize(uuid,uuid) to authenticated;
grant execute on function public.mark_media_ready(uuid,uuid,uuid,bigint),public.media_cleanup_jobs(),public.finish_media_cleanup(uuid,text) to service_role;
