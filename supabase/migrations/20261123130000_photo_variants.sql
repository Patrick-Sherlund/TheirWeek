create function tw_private.valid_photo_variants(v jsonb) returns boolean
language sql immutable set search_path='' as $$
    select case when jsonb_typeof(v)='object' then
        v ?& array['thumb','preview','full'] and (v-'thumb'-'preview'-'full')='{}'::jsonb
        and not exists(select 1 from jsonb_each_text(v) item
            where item.value is null or item.value not in ('thumb','preview','full')
                or v->>item.value is distinct from item.value)
        else false end
$$;
alter table tw_private.assets
    add column variants jsonb not null default '{"thumb":"thumb","preview":"preview","full":"full"}'
        check(tw_private.valid_photo_variants(variants)),
    add column requested_variants jsonb check(requested_variants is null or tw_private.valid_photo_variants(requested_variants));

-- Concurrent finalizers for an immutable reservation cannot publish different physical keys.
create function public.prepare_media_finalize(p_family uuid,p_asset uuid,p_variants jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare m tw_private.members:=tw_private.member(p_family); a tw_private.assets;
begin
    if not tw_private.valid_photo_variants(p_variants) then raise exception 'Invalid photo variants'; end if;
    select * into strict a from tw_private.assets where id=p_asset and family_id=p_family
        and member_id=m.id and state<>'deleting' for update;
    if a.state='staging' then
        if a.created_at<=now()-interval '24 hours' then raise exception 'Upload expired'; end if;
        if a.requested_variants is not null and a.requested_variants<>p_variants then raise exception 'Upload rendition plan changed'; end if;
        update tw_private.assets set requested_variants=p_variants where id=a.id and requested_variants is null;
    elsif a.variants<>p_variants then
        raise exception 'Upload rendition plan changed';
    end if;
    return jsonb_build_object('state',a.state,'bytes',a.budget,'variants',a.variants);
end $$;

create function public.mark_media_ready(p_family uuid,p_asset uuid,p_uploader uuid,p_bytes bigint,p_variants jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare a tw_private.assets;
begin
    select * into strict a from tw_private.assets where id=p_asset and family_id=p_family and uploader=p_uploader for update;
    if a.state in ('ready','attached') and a.actual_bytes=p_bytes and a.variants=p_variants then return; end if;
    if a.state<>'staging' or a.created_at<=now()-interval '24 hours' or p_bytes is null or p_bytes not between 1 and a.budget
        or not tw_private.valid_photo_variants(p_variants) or coalesce(a.requested_variants,a.variants) is distinct from p_variants
        or not exists(select 1 from tw_private.members m where m.id=a.member_id and m.ended_at is null) then
        raise exception 'Reservation unavailable';
    end if;
    update tw_private.assets set state='ready',actual_bytes=p_bytes,variants=p_variants where id=a.id;
end $$;
-- The previous service signature still publishes legacy three-object uploads.
create or replace function public.mark_media_ready(p_family uuid,p_asset uuid,p_uploader uuid,p_bytes bigint)
returns void language sql security definer set search_path='' as $$
    select public.mark_media_ready(p_family,p_asset,p_uploader,p_bytes,'{"thumb":"thumb","preview":"preview","full":"full"}')
$$;

create or replace function tw_private.can_download(k text) returns boolean language sql stable security definer set search_path='' as $$
    select exists(select 1 from tw_private.assets a join tw_private.records r on r.id=a.record_id
        join tw_private.members m on m.family_id=r.family_id
        where a.state='attached' and m.user_id=auth.uid() and m.ended_at is null and tw_private.visible(r,m)
            and exists(select 1 from jsonb_each_text(a.variants) v
                where k=a.family_id::text||'/'||a.id::text||'/'||v.value||'.jpg'))
$$;
create or replace function tw_private.record_json(r tw_private.records,m tw_private.members) returns jsonb language sql stable set search_path='' as $$
    select jsonb_build_object('id',r.id,'family_id',r.family_id,'author',r.author,'kind',r.kind,'payload',r.payload,
        'revision',r.revision,'created_at',r.created_at,'recipients',case when m.role='parent' then
            (select coalesce(jsonb_agg(v.user_id order by v.user_id),'[]') from tw_private.members v where v.id=any(r.recipients) and v.ended_at is null)
            else '[]'::jsonb end)
        || coalesce((select jsonb_build_object('variants',a.variants) from tw_private.assets a
            where a.record_id=r.id and a.family_id=r.family_id and a.state='attached'),'{}'::jsonb)
$$;
revoke all on function tw_private.valid_photo_variants(jsonb),public.prepare_media_finalize(uuid,uuid,jsonb),
    public.mark_media_ready(uuid,uuid,uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function public.prepare_media_finalize(uuid,uuid,jsonb) to authenticated;
grant execute on function public.mark_media_ready(uuid,uuid,uuid,bigint,jsonb) to service_role;
