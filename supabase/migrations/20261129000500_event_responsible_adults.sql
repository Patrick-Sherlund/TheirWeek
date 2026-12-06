-- Base event fields contain strings. Saved recurrence overrides contain native JSON arrays.
create function tw_private.event_adult_ids(details jsonb) returns uuid[]
language plpgsql immutable set search_path = '' as $$
declare
    ids uuid[] := '{}';
    selection jsonb;
    item jsonb;
    adult uuid;
begin
    if details ? 'responsibleAdultIDs' then
        selection := (details->>'responsibleAdultIDs')::jsonb;
        if jsonb_typeof(selection) is distinct from 'array'
           or nullif(details->>'responsibleAdultID','') is not null
           or nullif(details->>'responsibleAdultName','') is not null then
            raise exception 'Invalid responsible adult selection';
        end if;
        for item in select jsonb_array_elements(selection) loop
            if jsonb_typeof(item) <> 'string' then raise exception 'Invalid responsible adult'; end if;
            adult := (item #>> '{}')::uuid;
            if adult = any(ids) then raise exception 'Adult is selected twice'; end if;
            ids := array_append(ids, adult);
        end loop;
    elsif nullif(details->>'responsibleAdultID','') is not null then
        ids := array[(details->>'responsibleAdultID')::uuid];
    end if;
    return ids;
end $$;

create function tw_private.check_event_assignments(fid uuid, details jsonb, previous_details jsonb)
returns void language plpgsql set search_path = '' as $$
declare
    previous_ids uuid[] := tw_private.event_adult_ids(previous_details);
    adult uuid;
begin
    foreach adult in array tw_private.event_adult_ids(details) loop
        if not adult = any(previous_ids) and not exists (
            select 1 from tw_private.members m where m.family_id = fid and m.user_id = adult and m.ended_at is null
        ) then raise exception 'Select an adult in this family'; end if;
    end loop;
    -- The full selection has been checked, including any historical single ID.
    perform tw_private.check_event_details(fid, details, details->>'responsibleAdultID');
end $$;

create or replace function tw_private.validate_event_assignments() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
    previous_data jsonb := case when tg_op = 'UPDATE' then old.payload else '{}'::jsonb end;
    edit record;
    details jsonb;
    prior text;
begin
    perform tw_private.check_event_assignments(new.family_id, new.payload, previous_data);
    for edit in select key,value from jsonb_each_text(new.payload) where key like 'one.%' or key like 'after.%' loop
        if edit.value is not distinct from previous_data->>edit.key then continue; end if;
        perform tw_private.day_key(substr(edit.key,strpos(edit.key,'.') + 1));
        if edit.value = 'deleted' then continue; end if;
        details := edit.value::jsonb;
        if details ? 'childIDs' and jsonb_typeof(details->'childIDs') is distinct from 'array' then
            raise exception 'Invalid occurrence child selection';
        end if;
        if details ? 'responsibleAdultIDs' and jsonb_typeof(details->'responsibleAdultIDs') is distinct from 'array' then
            raise exception 'Invalid occurrence adult selection';
        end if;
        prior := previous_data->>edit.key;
        if prior is null then
            -- A new override starts from the previously effective weekly segment.
            select value into prior from jsonb_each_text(previous_data)
                where key like 'after.%' and split_part(key,'.',2) <= split_part(edit.key,'.',2)
                order by key desc limit 1;
        end if;
        perform tw_private.check_event_assignments(new.family_id, details,
            case when prior = 'deleted' then '{}'::jsonb when prior is null then previous_data else prior::jsonb end);
    end loop;
    return new;
end $$;

create function tw_private.remove_event_adult(details jsonb, removed uuid)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare
    ids uuid[] := tw_private.event_adult_ids(details);
    result jsonb;
begin
    if not removed = any(ids) then return details; end if;
    ids := array_remove(ids, removed);
    result := details - 'responsibleAdultID' - 'responsibleAdultName' - 'responsibleAdultIDs';
    case cardinality(ids)
        when 0 then return result;
        when 1 then return result || jsonb_build_object('responsibleAdultID',ids[1]);
        else return result || jsonb_build_object('responsibleAdultIDs',
            case when jsonb_typeof(details->'responsibleAdultIDs') = 'string'
                then to_jsonb(to_jsonb(ids)::text) else to_jsonb(ids) end);
    end case;
end $$;

create or replace function tw_private.clear_deleted_event_adult() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
    event record;
    edit record;
    data jsonb;
    revised jsonb;
begin
    if not exists(select 1 from tw_private.deletion_jobs where user_id = new.user_id) then return new; end if;
    for event in select id,payload from tw_private.records
        where family_id = new.family_id and kind = 'event' and author <> new.user_id
          and strpos(lower(payload::text), new.user_id::text) > 0 for update loop
        data := tw_private.remove_event_adult(event.payload, new.user_id);
        for edit in select key,value from jsonb_each_text(data)
            where (key like 'one.%' or key like 'after.%') and strpos(lower(value),new.user_id::text) > 0 loop
            revised := tw_private.remove_event_adult(edit.value::jsonb, new.user_id);
            if revised <> edit.value::jsonb then
                data := jsonb_set(data, array[edit.key], to_jsonb(revised::text));
            end if;
        end loop;
        if data <> event.payload then
            update tw_private.records set payload = data, revision = revision + 1 where id = event.id;
        end if;
    end loop;
    return new;
end $$;

revoke all on function tw_private.event_adult_ids(jsonb), tw_private.check_event_assignments(uuid,jsonb,jsonb),
    tw_private.remove_event_adult(jsonb,uuid) from public,anon,authenticated;
