-- Calendar can edit the children sharing a schedule without supplying a rotation for other siblings.
create function public.submit_custody_setup(
    p_family_id uuid, p_operation_id uuid, p_child_ids uuid[], p_proposals jsonb, p_entire_family boolean
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    m tw_private.members;
    item jsonb;
    entry tw_private.records;
    pending tw_private.records;
    expected bigint;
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
       or p_operation_id is null or p_child_ids is null or p_entire_family is null then raise exception 'Missing schedules'; end if;

    -- A check-only Save has no changes or receipt. Validate it against the current schedules every time.
    replayed := case when jsonb_array_length(p_proposals) = 0 then false
        else tw_private.replay(p_family_id, p_operation_id, jsonb_build_array(
            case when p_entire_family then 'custody_setup' else 'custody_edit' end, p_child_ids, p_proposals
        )) end;
    if not replayed then
        select array_agg(id order by id) into children from tw_private.records
        where family_id = p_family_id and kind = 'child' and (p_entire_family or id = any(p_child_ids));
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
            expected := coalesce((item->>'expectedRevision')::bigint, 0);
            select * into pending from tw_private.records where family_id = p_family_id and kind = 'proposal'
                and payload->>'type' = 'cycle' and payload->>'child' = cid::text and payload->>'status' = 'pending';
            if expected = 0 and found then
                raise exception 'This child already has a pending rotation' using errcode='40001';
            elsif expected <> 0 then
                if pending.id is distinct from rid or pending.revision is distinct from expected then
                    raise exception 'The pending schedule changed. Review it again.' using errcode='40001';
                end if;
                if pending.payload->>'proposer' is distinct from m.user_id::text then
                    raise exception 'The other parent proposed this schedule' using errcode='42501';
                end if;
            end if;
            result := result || jsonb_build_array(public.put_record(p_family_id, rid, 'proposal', item->'payload', '{}', expected, gen_random_uuid()));
            insert into tw_private.custody_setup_items(record_id, batch_id) values (rid, batch)
                on conflict (record_id) do update set batch_id=excluded.batch_id;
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
    -- A changed child and the pending siblings in this child scope were reviewed in the same editor.
    -- Keep their approvals independent of order. Counterproposals remain detached.
    if not replayed and cardinality(seen) > 0 then
        update tw_private.custody_setup_items i set batch_id=batch
        from tw_private.records r join tw_private.families f on f.id=r.family_id
        where i.record_id=r.id and i.batch_id<>batch and r.family_id=p_family_id
          and r.payload->>'status'='pending' and r.payload->>'proposer'=m.user_id::text
          and r.payload->>'baseRevision'=f.schedule_revision::text and (r.payload->>'child')::uuid=any(p_child_ids);
    end if;
    return result;
end $$;

-- Keep the original RPC and its idempotency signatures for clients completing onboarding.
create or replace function public.submit_custody_setup(p_family_id uuid, p_operation_id uuid, p_child_ids uuid[], p_proposals jsonb)
returns jsonb language sql security invoker set search_path = '' as $$
    select public.submit_custody_setup(p_family_id, p_operation_id, p_child_ids, p_proposals, true);
$$;

revoke all on function public.submit_custody_setup(uuid, uuid, uuid[], jsonb, boolean) from public, anon, authenticated;
grant execute on function public.submit_custody_setup(uuid, uuid, uuid[], jsonb, boolean) to authenticated;
