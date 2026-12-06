-- A calendar event remains one versioned family record. Its children may differ
-- for one occurrence or a future segment of a repeating event.
create function tw_private.check_event_details(fid uuid, details jsonb, previous_adult text)
returns void language plpgsql set search_path = '' as $$
declare
    start_day date := tw_private.day_key(details->>'date');
    end_day date := tw_private.day_key(coalesce(details->>'endDate', details->>'date'));
    starts integer;
    ends integer;
    children jsonb;
    child text;
    seen uuid[] := '{}';
    adult text := nullif(details->>'responsibleAdultID', '');
begin
    if jsonb_typeof(details) is distinct from 'object' or nullif(trim(details->>'title'), '') is null then
        raise exception 'Event title required';
    end if;
    if jsonb_typeof(details->'location') not in ('string','null') or
       jsonb_typeof(details->'responsibleAdultID') not in ('string','null') then
        raise exception 'Invalid event details';
    end if;
    if end_day < start_day then raise exception 'Event ends before its start'; end if;
    if coalesce(details->>'allDay', 'true') not in ('true', 'false') then raise exception 'Invalid event type'; end if;
    if details->>'allDay' = 'false' then
        starts := coalesce((details->>'minute')::integer, 540);
        ends := coalesce((details->>'endMinute')::integer, 600);
        if starts not between 0 and 1439 or ends not between 0 and 1440 or (end_day = start_day and ends <= starts) then
            raise exception 'Event must end after it starts';
        end if;
    end if;
    if details ? 'childIDs' then
        -- Family record payload fields are strings. Recurrence values carry a native JSON array.
        children := (details->>'childIDs')::jsonb;
        if jsonb_typeof(children) is distinct from 'array' or jsonb_array_length(children) = 0 then
            raise exception 'Select at least one child';
        end if;
        if nullif(details->>'child', '') is not null and (details->>'child')::uuid is distinct from (children->>0)::uuid then
            raise exception 'Event child assignments disagree';
        end if;
        for child in select jsonb_array_elements_text(children) loop
            perform tw_private.check_child(fid, child);
            if child::uuid = any(seen) then raise exception 'Child is selected twice'; end if;
            seen := array_append(seen, child::uuid);
        end loop;
    end if;
    -- Retain a historical assignment on other edits after the adult leaves.
    if adult is not null and adult is distinct from previous_adult and not exists(
        select 1 from tw_private.members where family_id = fid and user_id = adult::uuid and ended_at is null
    ) then
        raise exception 'Select an adult in this family';
    end if;
end $$;

create function tw_private.validate_event_assignments() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
    previous_data jsonb := case when tg_op = 'UPDATE' then old.payload else '{}'::jsonb end;
    edit record;
    details jsonb;
    previous_adult text;
begin
    perform tw_private.check_event_details(new.family_id, new.payload, previous_data->>'responsibleAdultID');
    for edit in select key, value from jsonb_each_text(new.payload) where key like 'one.%' or key like 'after.%' loop
        if edit.value is not distinct from previous_data->>edit.key then continue; end if;
        perform tw_private.day_key(substr(edit.key, strpos(edit.key, '.') + 1));
        if edit.value = 'deleted' then continue; end if;
        details := edit.value::jsonb;
        if details ? 'childIDs' and jsonb_typeof(details->'childIDs') is distinct from 'array' then
            raise exception 'Invalid occurrence child selection';
        end if;
        previous_adult := case
            when previous_data->>edit.key is not null and previous_data->>edit.key <> 'deleted'
            then ((previous_data->>edit.key)::jsonb)->>'responsibleAdultID'
            else previous_data->>'responsibleAdultID'
        end;
        perform tw_private.check_event_details(new.family_id, details, previous_adult);
    end loop;
    return new;
end $$;

create trigger validate_event_assignments before insert or update of payload on tw_private.records
    for each row when (new.kind = 'event') execute function tw_private.validate_event_assignments();

create or replace function tw_private.prevent_orphan_children() returns trigger
language plpgsql security definer set search_path='' as $$
begin
    if old.kind = 'child' and exists(select 1 from tw_private.families where id = old.family_id) and
        exists(select 1 from tw_private.records r where r.family_id = old.family_id and r.id <> old.id and (
            (r.kind in ('proposal','event') and lower(r.payload->>'child') = old.id::text) or
            (r.kind in ('focus','school') and r.payload->>'childID' = old.id::text) or
            (r.kind = 'meal' and (r.payload->>'childIDs')::jsonb ? old.id::text) or
            (r.kind = 'event' and (
                lower(r.payload->>'childIDs')::jsonb ? old.id::text or exists(
                    select 1 from jsonb_each_text(r.payload) edit where
                        case when (edit.key like 'one.%' or edit.key like 'after.%') and edit.value like '%"childIDs"%'
                             then lower(edit.value::jsonb->>'childIDs')::jsonb ? old.id::text else false end
                )
            ))
        )) then
        raise exception 'This child has family history';
    end if;
    return old;
end $$;

revoke all on function tw_private.check_event_details(uuid,jsonb,text),tw_private.validate_event_assignments()
    from public,anon,authenticated;

-- Account deletion already ends each membership under its family lock. Remove
-- the optional assignment from other parents' retained events in that transaction.
create function tw_private.clear_deleted_event_adult() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
    event record;
    edit record;
    data jsonb;
    occurrence jsonb;
begin
    if not exists(select 1 from tw_private.deletion_jobs where user_id = new.user_id) then return new; end if;
    for event in select id, payload from tw_private.records
        where family_id = new.family_id and kind = 'event' and author <> new.user_id
          and strpos(lower(payload::text), new.user_id::text) > 0 loop
        data := event.payload;
        if lower(data->>'responsibleAdultID') = new.user_id::text then data := data - 'responsibleAdultID'; end if;
        for edit in select key, value from jsonb_each_text(data)
            where (key like 'one.%' or key like 'after.%') and strpos(lower(value),new.user_id::text) > 0
            loop
                occurrence := edit.value::jsonb;
                if lower(occurrence->>'responsibleAdultID') = new.user_id::text then
                    data := jsonb_set(data, array[edit.key], to_jsonb((occurrence - 'responsibleAdultID')::text));
                end if;
            end loop;
        if data <> event.payload then
            update tw_private.records set payload = data, revision = revision + 1 where id = event.id;
        end if;
    end loop;
    return new;
end $$;
create trigger clear_deleted_event_adult after update of ended_at on tw_private.members
    for each row when (new.ended_at is not null) execute function tw_private.clear_deleted_event_adult();
revoke all on function tw_private.clear_deleted_event_adult() from public,anon,authenticated;
