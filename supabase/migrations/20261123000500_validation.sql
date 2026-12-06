create function tw_private.check_child(fid uuid,child text) returns void language plpgsql stable set search_path = '' as $$
begin
    if child is null or not exists(select 1 from tw_private.records where id=child::uuid and family_id=fid and kind='child') then raise exception 'Child is not in this family'; end if;
end $$;
create function tw_private.day_key(key text) returns date language plpgsql immutable set search_path = '' as $$
begin
    if key is null or key !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Expected a local calendar date'; end if;
    return key::date;
end $$;
create function tw_private.validate_record() returns trigger language plpgsql security definer set search_path = '' as $$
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
                or (cycle->>'zoneID') is distinct from (select time_zone from tw_private.families where id=new.family_id)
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
create trigger validate_fields before insert or update on tw_private.records for each row execute function tw_private.validate_record();
-- Keep only a cryptographic digest for retry detection. No historical captions or notes in operation receipts.
create or replace function tw_private.replay(fid uuid, op uuid, sig jsonb) returns boolean language plpgsql set search_path = '' as $$
declare saved tw_private.receipts; fingerprint jsonb:=to_jsonb(encode(extensions.digest(convert_to(sig::text,'UTF8'),'sha256'),'hex'));
begin
    insert into tw_private.receipts(user_id,operation_id,family_id,signature) values(tw_private.actor(),op,fid,fingerprint) on conflict do nothing;
    if found then return false; end if;
    select * into strict saved from tw_private.receipts where user_id=tw_private.actor() and operation_id=op;
    if saved.family_id<>fid or saved.signature<>fingerprint then raise exception 'Operation identifier already used'; end if;
    return true;
end $$;
do $$ declare tbl regclass; begin
 for tbl in select oid::regclass from pg_class where relkind='r' and relnamespace='tw_private'::regnamespace loop
    execute format('alter table %s enable row level security',tbl);
 end loop;
end $$;
revoke all on all functions in schema tw_private from public,anon,authenticated;
revoke all on all tables in schema tw_private from public,anon,authenticated;
grant execute on function tw_private.can_upload(text),tw_private.can_download(text) to authenticated;
