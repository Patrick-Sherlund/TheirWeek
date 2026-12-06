-- A transactionally incremented version avoids missing commits that acquire sequence IDs out of order.
create table tw_private.mailbox_versions (
    user_id uuid primary key references auth.users on delete cascade, version bigint not null
);
create function tw_private.bump_mailbox_version() returns trigger
language plpgsql security definer set search_path='' as $$
begin
    insert into tw_private.mailbox_versions values (new.recipient_id,1)
    on conflict(user_id) do update set version=tw_private.mailbox_versions.version+1;
    return null;
end $$;
create trigger mailbox_version after insert on public.family_invalidations
for each row execute function tw_private.bump_mailbox_version();

create index history_meal_day on tw_private.records(family_id,(payload->>'day') desc,id desc) where kind='meal';
create index history_school_week on tw_private.records(family_id,(payload->>'week') desc,id desc) where kind='school';
create index history_story_page on tw_private.records(family_id,created_at desc,id desc) where kind='story';

create function tw_private.sync_version(m tw_private.members) returns text
language sql stable set search_path='' as $$
    select m.id::text || '/' || coalesce((select version from tw_private.mailbox_versions where user_id=m.user_id),0)::text
        || '/' || (now() at time zone f.time_zone)::date::text from tw_private.families f where f.id=m.family_id
$$;

create function tw_private.history_key(r tw_private.records) returns text language sql stable set search_path='' as $$
    select case r.kind when 'meal' then r.payload->>'day' when 'school' then r.payload->>'week'
      else to_char(r.created_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US') end
$$;

create function tw_private.history_page(m tw_private.members, category text, after_id text, initial boolean)
returns jsonb language plpgsql stable set search_path='' as $$
declare
    local_day date; minimum_day text; anchor tw_private.records; batch jsonb; continuation text;
begin
    if category not in ('meal','school','story') then raise exception 'Unknown history type'; end if;
    if category <> 'story' and m.role <> 'parent' then return jsonb_build_object('records','[]'::jsonb,'next',null); end if;
    select (now() at time zone f.time_zone)::date into local_day from tw_private.families f where f.id=m.family_id;
    minimum_day := case category when 'meal' then (local_day - 29)::text when 'school' then (local_day - 83)::text else '' end;
    if after_id is not null and after_id <> 'start' then
        select r.* into strict anchor from tw_private.records r where r.id=after_id::uuid and r.kind=category
            and r.family_id=m.family_id and tw_private.visible(r,m);
    end if;
    if initial and category<>'story' then
        select coalesce(jsonb_agg(tw_private.record_json(r,m) order by tw_private.history_key(r) desc,r.id desc),'[]'),
           (array_agg(r.id::text order by tw_private.history_key(r),r.id))[1]
           into batch, continuation from tw_private.records r where r.family_id=m.family_id and r.kind=category
               and tw_private.history_key(r)>=minimum_day and tw_private.visible(r,m);
        if exists(select from tw_private.records r where r.family_id=m.family_id and r.kind=category
                and tw_private.history_key(r)<minimum_day and tw_private.visible(r,m)) then
            continuation := coalesce(continuation,'start');
        else continuation := null; end if;
    else
        with candidates as (
            select r,tw_private.history_key(r) k from tw_private.records r where r.family_id=m.family_id and r.kind=category and tw_private.visible(r,m)
                and (anchor.id is null or (tw_private.history_key(r),r.id)<(tw_private.history_key(anchor),anchor.id))
            order by k desc,r.id desc limit 21
        ), numbered as (
            select r,row_number() over(order by k desc,(r).id desc) n from candidates
        )
        select coalesce(jsonb_agg(tw_private.record_json(r,m) order by n) filter(where n<=20),'[]'),
           case when count(*)>20 then max((r).id::text) filter(where n=20) end into batch,continuation from numbered;
    end if;
    return jsonb_build_object('records',batch,'next',continuation);
end $$;

create function public.sync_family_window(p_family_id uuid,p_known_version text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
    m tw_private.members := tw_private.member(p_family_id);
    stamp text := tw_private.sync_version(m);
    rows jsonb; page jsonb; next_pages jsonb := '{}'; category text;
begin
    if stamp=p_known_version then return jsonb_build_object('version',stamp); end if;
    -- Keep compact recurrence definitions; only render occurrences for the iPhone's visible month.
    select coalesce(jsonb_agg(tw_private.record_json(r,m)),'[]') into rows from tw_private.records r
        where m.role='parent' and r.family_id=p_family_id and r.kind in ('child','focus','proposal','event') and tw_private.visible(r,m);
    foreach category in array array['story','meal','school'] loop
        page := tw_private.history_page(m,category,null,true);
        rows := rows || (page->'records');
        if page->>'next' is not null then next_pages := next_pages || jsonb_build_object(category,page->>'next'); end if;
    end loop;
    return jsonb_build_object('version',stamp,'records',rows,'next',next_pages);
end $$;
create function public.read_history_page(p_family_id uuid,p_kind text,p_after text,p_version text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m tw_private.members := tw_private.member(p_family_id); stamp text := tw_private.sync_version(m);
begin
    if stamp is distinct from p_version then return jsonb_build_object('version',stamp); end if;
    return tw_private.history_page(m,p_kind,p_after,false) || jsonb_build_object('version',stamp);
end $$;
revoke all on function public.sync_family_window(uuid,text),public.read_history_page(uuid,text,text,text) from public,anon;
grant execute on function public.sync_family_window(uuid,text),public.read_history_page(uuid,text,text,text) to authenticated;
