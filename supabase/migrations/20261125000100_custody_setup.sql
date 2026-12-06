-- One final Save submits all new child rotations under the same family lock.
create table tw_private.custody_setup_items (
    record_id uuid primary key references tw_private.records(id) on delete cascade,
    batch_id uuid not null
);
create index custody_setup_batch on tw_private.custody_setup_items(batch_id);
alter table tw_private.custody_setup_items enable row level security;
revoke all on tw_private.custody_setup_items from public, anon, authenticated;

create function public.submit_custody_setup(p_family_id uuid, p_operation_id uuid, p_child_ids uuid[], p_proposals jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    m tw_private.members;
    item jsonb;
    entry tw_private.records;
    rid uuid;
    cid uuid;
    seen uuid[] := '{}';
    children uuid[];
    result jsonb := '[]';
    replayed boolean;
    batch uuid := gen_random_uuid();
begin
    perform 1 from tw_private.families where id = p_family_id for update;
    m := tw_private.member(p_family_id);
    if m.role <> 'parent' then raise exception 'Parent membership required' using errcode = '42501'; end if;
    if jsonb_typeof(p_proposals) is distinct from 'array'
       or p_operation_id is null or p_child_ids is null then raise exception 'Missing schedules'; end if;

    -- A check-only Save has no changes or receipt. Validate it against the current schedules every time.
    replayed := case when jsonb_array_length(p_proposals) = 0 then false
        else tw_private.replay(p_family_id, p_operation_id, jsonb_build_array('custody_setup', p_child_ids, p_proposals)) end;
    if not replayed then
        select array_agg(id order by id) into children from tw_private.records where family_id = p_family_id and kind = 'child';
        if children is null or (select array_agg(i order by i) from unnest(p_child_ids) i) is distinct from children then
            raise exception 'The family children changed. Review the schedules again.' using errcode = '40001';
        end if;
    end if;

    for item in select value from jsonb_array_elements(p_proposals) loop
        rid := (item->>'id')::uuid;
        cid := (item->'payload'->>'child')::uuid;
        if rid is null or cid is null or cid = any(seen) or not cid = any(p_child_ids)
           or item->'payload'->>'type' is distinct from 'cycle' or item->'payload'->>'status' is distinct from 'pending'
           then raise exception 'Each child needs one custody rotation'; end if;
        seen := array_append(seen, cid);
        if replayed then
            select * into strict entry from tw_private.records where id = rid and family_id = p_family_id;
            result := result || jsonb_build_array(tw_private.record_json(entry, m));
        else
            if exists(select 1 from tw_private.records where family_id = p_family_id and kind = 'proposal'
                and payload->>'type' = 'cycle' and payload->>'child' = cid::text and payload->>'status' = 'pending') then
                raise exception 'A child already has a pending schedule. Review it before sending another.' using errcode = '40001';
            end if;
            result := result || jsonb_build_array(public.put_record(p_family_id, rid, 'proposal', item->'payload', '{}', 0, gen_random_uuid()));
            insert into tw_private.custody_setup_items(record_id, batch_id) values (rid, batch);
        end if;
    end loop;
    if not replayed and exists(
        select 1 from unnest(p_child_ids) c(child_id)
        where c.child_id <> all(seen) and not exists(
            select 1 from tw_private.records r where r.family_id = p_family_id and r.kind = 'proposal'
              and r.payload->>'type' = 'cycle' and r.payload->>'child' = c.child_id::text
              and r.payload->>'status' in ('pending', 'approved'))
    ) then
        raise exception 'A child still needs a schedule. Review the family and try again.' using errcode = '40001';
    end if;
    return result;
end $$;

-- These siblings were reviewed together and affect distinct children. An approval advances their
-- still-current base revision. An intervening unrelated approval leaves the requests stale.
create function tw_private.advance_custody_setup_siblings() returns trigger language plpgsql set search_path = '' as $$
declare submitted_batch uuid;
begin
    select batch_id into submitted_batch from tw_private.custody_setup_items where record_id = new.id;
    if submitted_batch is not null then
        update tw_private.records r set
            payload = jsonb_set(r.payload, '{baseRevision}', to_jsonb(((new.payload->>'baseRevision')::bigint + 1)::text)),
            revision = r.revision + 1
        from tw_private.custody_setup_items i
        where i.batch_id = submitted_batch and i.record_id = r.id and r.id <> new.id and r.family_id = new.family_id
          and r.payload->>'status' = 'pending' and r.payload->>'baseRevision' = new.payload->>'baseRevision'
          and r.payload->>'child' <> new.payload->>'child';
    end if;
    return null;
end $$;
create trigger advance_custody_setup_siblings after update on tw_private.records for each row
when (old.kind = 'proposal' and old.payload->>'status' = 'pending' and new.payload->>'status' = 'approved')
execute function tw_private.advance_custody_setup_siblings();

-- A counterproposal changes the reviewed set and proceeds through the normal single-child rules.
create function tw_private.detach_custody_setup_counter() returns trigger language plpgsql set search_path = '' as $$
begin
    delete from tw_private.custody_setup_items where record_id = new.id;
    return null;
end $$;
create trigger detach_custody_setup_counter after update on tw_private.records for each row
when (old.kind = 'proposal' and old.payload->>'status' = 'pending' and new.payload->>'status' = 'pending'
      and old.payload->>'proposer' is distinct from new.payload->>'proposer')
execute function tw_private.detach_custody_setup_counter();

revoke all on function tw_private.advance_custody_setup_siblings(), tw_private.detach_custody_setup_counter(),
    public.submit_custody_setup(uuid, uuid, uuid[], jsonb) from public, anon, authenticated;
grant execute on function public.submit_custody_setup(uuid, uuid, uuid[], jsonb) to authenticated;
