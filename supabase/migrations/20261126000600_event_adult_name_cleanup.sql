-- Deletion clears the saved display name alongside the assignment in base and recurring events.
create or replace function tw_private.clear_deleted_event_adult() returns trigger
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
        if lower(data->>'responsibleAdultID') = new.user_id::text then data := data - 'responsibleAdultID' - 'responsibleAdultName'; end if;
        for edit in select key, value from jsonb_each_text(data)
            where (key like 'one.%' or key like 'after.%') and strpos(lower(value),new.user_id::text) > 0
            loop
                occurrence := edit.value::jsonb;
                if lower(occurrence->>'responsibleAdultID') = new.user_id::text then
                    data := jsonb_set(data, array[edit.key], to_jsonb((occurrence - 'responsibleAdultID' - 'responsibleAdultName')::text));
                end if;
            end loop;
        if data <> event.payload then
            update tw_private.records set payload = data, revision = revision + 1 where id = event.id;
        end if;
    end loop;
    return new;
end $$;
