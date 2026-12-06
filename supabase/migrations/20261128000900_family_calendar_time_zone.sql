-- Only an explicit edit by an active parent changes a shared calendar's time zone.
create function public.set_family_time_zone(p_family_id uuid, p_time_zone text, p_expected_time_zone text)
returns text language plpgsql security definer set search_path = '' as $$
declare
    member tw_private.members := tw_private.parent(p_family_id);
    current_zone text;
begin
    select f.time_zone into strict current_zone from tw_private.families f where f.id = p_family_id for update;
    perform 1 from tw_private.members m where m.id = member.id and m.role = 'parent' and m.ended_at is null for share;
    if not found then raise exception 'Parent permission required' using errcode = '42501'; end if;

    -- A lost response can be retried. A different parent's intervening edit must be reviewed.
    if current_zone = p_time_zone then return current_zone; end if;
    if current_zone is distinct from p_expected_time_zone then
        raise exception 'The family calendar time zone changed. Review the current zone and try again.' using errcode = '40001';
    end if;
    if not exists(select 1 from pg_catalog.pg_timezone_names where name = p_time_zone) then
        raise exception 'Choose a valid calendar time zone.' using errcode = '22023';
    end if;

    update tw_private.families set time_zone = p_time_zone where id = p_family_id;
    insert into public.family_invalidations(recipient_id)
        select user_id from tw_private.members where family_id = p_family_id and ended_at is null;
    update tw_private.google_links set due_at = now(), generation = generation + 1
        where family_id = p_family_id and state = 'connected';
    return p_time_zone;
end $$;
revoke all on function public.set_family_time_zone(uuid,text,text) from public, anon, authenticated;
grant execute on function public.set_family_time_zone(uuid,text,text) to authenticated;

-- A decision on an already-submitted rotation keeps its authored time zone. New or
-- revised terms must still use the calendar's current zone and pass the existing checks.
create or replace function tw_private.validate_record() returns trigger language plpgsql security definer set search_path = '' as $$
declare data jsonb:=new.payload; cycle jsonb; custom_blocks jsonb; child text; parent_count integer; block jsonb;
begin
    if new.kind='child' then
        if nullif(trim(data->>'name'),'') is null or length(data->>'name')>100 then raise exception 'Invalid child name'; end if;
    elsif new.kind in ('focus','school') then
        perform tw_private.check_child(new.family_id,data->>'childID');
        if new.kind='school' then perform tw_private.day_key(data->>'week'); end if;
    elsif new.kind='meal' then
        perform tw_private.day_key(data->>'day');
        custom_blocks:=(data->>'childIDs')::jsonb;
        if jsonb_typeof(custom_blocks) is distinct from 'array' or jsonb_array_length(custom_blocks) not between 1 and 100 then raise exception 'Select one or more children'; end if;
        for child in select jsonb_array_elements_text(custom_blocks) loop perform tw_private.check_child(new.family_id,child); end loop;
    elsif new.kind='event' then
        if nullif(data->>'child','') is not null then perform tw_private.check_child(new.family_id,data->>'child'); end if;
        perform tw_private.day_key(data->>'date');
        if nullif(trim(data->>'title'),'') is null then raise exception 'Event title required'; end if;
    elsif new.kind='proposal' then
        perform tw_private.check_child(new.family_id,data->>'child');
        -- Final decisions are validated against the original immutable pending payload. Allow deletion
        -- cleanup to anonymize accepted history after the departing parent's membership ends.
        if tg_op='UPDATE' and old.payload->>'status'='approved' then return new; end if;
        perform tw_private.day_key(data->>'start');
        if data->>'type'='exception' then
            if tw_private.day_key(data->>'end')<tw_private.day_key(data->>'start') then raise exception 'Date range is reversed'; end if;
            if not exists(select 1 from tw_private.members where family_id=new.family_id and role='parent' and ended_at is null and user_id=(data->>'replacement')::uuid) then raise exception 'Select a parent in this family'; end if;
        else
            cycle:=(data->>'cycle')::jsonb;
            if jsonb_typeof(cycle) is distinct from 'object' or cycle->>'pattern' is null or cycle->>'pattern' not in ('2–2–3','Alternating weeks','2–2–5–5','Custom')
                or (cycle->>'anchor') is distinct from (data->>'start')
                or ((cycle->>'zoneID') is distinct from (select time_zone from tw_private.families where id=new.family_id)
                    and not coalesce(tg_op='UPDATE' and new.family_id=old.family_id and old.kind='proposal'
                             and old.payload->>'type'='cycle' and old.payload->>'cycle'=data->>'cycle', false))
                or jsonb_typeof(cycle->'startsWithA') is distinct from 'boolean' or jsonb_typeof(cycle->'alternateChoiceA') is distinct from 'boolean'
                then raise exception 'Invalid custody cycle'; end if;
            select count(*) into parent_count from tw_private.members where family_id=new.family_id and role='parent' and ended_at is null and user_id in ((cycle->>'parentA')::uuid,(cycle->>'parentB')::uuid);
            if parent_count<>2 then raise exception 'Cycle requires both parents'; end if;
            if cycle->>'handoffMinute' is not null and (cycle->>'handoffMinute')::integer not between 0 and 1439 then raise exception 'Invalid handoff time'; end if;
            custom_blocks:=cycle->'blocks';
            if jsonb_typeof(custom_blocks) is distinct from 'array' or jsonb_array_length(custom_blocks)>14 or (cycle->>'pattern'='Custom' and jsonb_array_length(custom_blocks)=0) then raise exception 'Invalid blocks'; end if;
            for block in select jsonb_array_elements(custom_blocks) loop
                if jsonb_typeof(block->'firstParent') is distinct from 'boolean' or (block->>'days') is null or (block->>'days')::integer not between 1 and 28 then raise exception 'Invalid block length'; end if;
            end loop;
        end if;
    elsif new.kind='story' then
        if data->>'status'='published' then new.payload:=jsonb_set(data,'{publisherID}',to_jsonb(new.publisher::text));
        else new.payload:=data-'publisherID'; end if;
    end if;
    return new;
end $$;
