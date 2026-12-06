-- A pending proposal is its own date reservation. The partial index includes requests
-- from earlier releases, even if two legacy proposals both name the same night.
-- Resolving one removes only its own index entry in the same transaction.
create index schedule_requests_pending on tw_private.records(family_id)
where kind = 'proposal' and payload->>'status' = 'pending'
  and payload->>'type' in ('swap', 'exception', 'pickup');

create function tw_private.request_dates(p jsonb) returns datemultirange
language sql immutable set search_path = '' as $$
    select case p->>'type'
        when 'swap' then (
            select range_agg(daterange(day, day, '[]'))
            from (select tw_private.day_key(value) as day
                  from jsonb_array_elements_text(tw_private.swap_leg(p, false) || tw_private.swap_leg(p, true))) nights
        )
        when 'exception' then datemultirange(daterange(tw_private.day_key(p->>'start'), tw_private.day_key(p->>'end'), '[]'))
        when 'pickup' then datemultirange(daterange(tw_private.day_key(p->>'start'), tw_private.day_key(p->>'start'), '[]'))
        else '{}'::datemultirange
    end
$$;

create or replace function tw_private.check_proposal(f tw_private.families, m tw_private.members,
                                                      old tw_private.records, data jsonb)
returns void language plpgsql set search_path = '' as $$
declare
    status text := data->>'status';
    actor_key text := m.user_id::text;
    previous text := lower(old.payload->>'proposer');
    requested datemultirange;
    conflict_id uuid;
    conflict_day date;
begin
    if m.role <> 'parent' or (select count(*) from tw_private.members where family_id = f.id and role = 'parent' and ended_at is null) <> 2 then
        raise exception 'Two active parents required';
    end if;
    if status is null or data->>'type' is null or data->>'type' not in ('cycle', 'exception', 'swap', 'pickup') then
        raise exception 'Invalid custody proposal';
    end if;

    if old.id is null then
        if status <> 'pending' or lower(data->>'proposer') is distinct from actor_key then
            raise exception 'Invalid new proposal or stale calendar';
        end if;
    else
        if old.payload->>'status' <> 'pending' then raise exception 'Custody decision is final'; end if;
        if status in ('approved', 'declined', 'withdrawn') then
            -- Older clients may omit the server-authored receipt fields.
            if (data - array['status','submittedAt','recipient']) <> (old.payload - array['status','submittedAt','recipient']) then
                raise exception 'Decision cannot alter proposal';
            end if;
            if (status = 'withdrawn') <> (previous = actor_key)
               or (status <> 'withdrawn' and old.payload ? 'recipient' and old.payload->>'recipient' <> actor_key) then
                raise exception 'Invalid decision actor' using errcode = '42501';
            end if;
        elsif status = 'pending' then
            if lower(data->>'proposer') is distinct from actor_key then raise exception 'Invalid proposer' using errcode = '42501'; end if;
            if previous = actor_key then
                if old.payload->>'type' is distinct from 'cycle' or data->>'type' is distinct from 'cycle'
                   or data->>'child' is distinct from old.payload->>'child' then
                    raise exception 'Only the current child rotation can be amended' using errcode = '42501';
                end if;
                if data->>'baseRevision' is distinct from old.payload->>'baseRevision'
                   or data->>'baseRevision' is distinct from f.schedule_revision::text then
                    raise exception 'Calendar has changed' using errcode = '40001';
                end if;
            elsif old.payload ? 'recipient' and old.payload->>'recipient' <> actor_key then
                raise exception 'Invalid counterproposal actor' using errcode = '42501';
            end if;
        else
            raise exception 'Invalid decision';
        end if;
    end if;

    if status = 'pending' and data->>'type' in ('swap', 'exception', 'pickup') then
        -- put_record owns the family row lock (before its idempotency/revision checks).
        -- All commands for either parent therefore inspect the preceding committed state.
        requested := tw_private.request_dates(data);
        select r.id, lower(requested * tw_private.request_dates(r.payload))
          into conflict_id, conflict_day
          from tw_private.records r
          where r.family_id = f.id and r.id is distinct from old.id
            and r.kind = 'proposal' and r.payload->>'status' = 'pending'
            and r.payload->>'type' in ('swap', 'exception', 'pickup')
            and requested && tw_private.request_dates(r.payload)
          order by 2, r.created_at, r.id limit 1;
        if found then
            raise exception 'A pending schedule request already reserves %.', to_char(conflict_day, 'YYYY-MM-DD')
                using errcode = 'PT409', detail = conflict_id::text;
        end if;
    end if;
    if status in ('pending','approved') and data->>'baseRevision' is distinct from f.schedule_revision::text then
        raise exception 'Calendar has changed';
    end if;
    if status = 'approved' then
        update tw_private.families set schedule_revision = schedule_revision + 1 where id = f.id;
    end if;
end
$$;

-- Stamp the latest submitted offer, including a counterproposal. Preserve the date of
-- an offer on a decision or an internal sibling base-revision update.
create function tw_private.stamp_schedule_request() returns trigger
language plpgsql security definer set search_path = '' as $$
declare receiver uuid;
begin
    if (tg_op = 'UPDATE' and old.payload->>'status' <> 'pending') or (tg_op = 'INSERT' and new.payload->>'status' <> 'pending') then return new; end if;
    new.payload := new.payload - array['recipient', 'submittedAt'];
    if tg_op = 'INSERT' or (new.payload->>'status' = 'pending'
        and (new.payload - 'baseRevision') is distinct from (old.payload - array['recipient','submittedAt','baseRevision'])) then
        select user_id into strict receiver from tw_private.members
          where family_id = new.family_id and role = 'parent' and ended_at is null
            and user_id <> (new.payload->>'proposer')::uuid;
        new.payload := new.payload || jsonb_build_object('recipient', receiver::text,
            'submittedAt', to_char(statement_timestamp() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
    else
        if old.payload ? 'recipient' then new.payload := new.payload || jsonb_build_object('recipient',old.payload->>'recipient'); end if;
        if old.payload ? 'submittedAt' then new.payload := new.payload || jsonb_build_object('submittedAt',old.payload->>'submittedAt'); end if;
    end if;
    return new;
end
$$;
create trigger stamp_schedule_request before insert or update on tw_private.records for each row
when (new.kind = 'proposal') execute function tw_private.stamp_schedule_request();

-- A pickup changes the handoff only. approved_overnight intentionally matches
-- only the three existing overnight rule kinds.
create function tw_private.validate_pickup() returns trigger
language plpgsql security definer set search_path = '' as $$
declare p jsonb := new.payload; children jsonb := (p->>'childIDs')::jsonb; child text;
begin
    if tg_op = 'UPDATE' and (old.payload->>'status' = 'approved' or p->>'status' in ('withdrawn','declined')) then return new; end if;
    perform tw_private.day_key(p->>'start');
    if p ? 'end' and p->>'start' is distinct from p->>'end' then raise exception 'Choose one pickup date'; end if;
    if coalesce(p->>'pickupMinute','') !~ '^[0-9]{1,4}$' or (p->>'pickupMinute')::integer >= 1440 then
        raise exception 'Choose a pickup time';
    end if;
    if not exists(select 1 from tw_private.members where family_id = new.family_id and role = 'parent'
            and ended_at is null and user_id = (p->>'replacement')::uuid) then raise exception 'Select a parent in this family'; end if;
    if children is null then children := jsonb_build_array(p->>'child'); end if;
    if jsonb_typeof(children) is distinct from 'array' or jsonb_array_length(children) = 0
        or children->>0 is distinct from p->>'child'
        or exists(select 1 from jsonb_array_elements_text(children) as c(value) group by value having count(*) > 1) then
        raise exception 'Choose children for this pickup';
    end if;
    for child in select jsonb_array_elements_text(children) loop
        perform tw_private.check_child(new.family_id, child);
        if child is distinct from child::uuid::text then raise exception 'Invalid child selection'; end if;
    end loop;
    return new;
end
$$;
drop trigger validate_fields on tw_private.records;
create trigger validate_fields before insert or update on tw_private.records for each row
when (new.kind <> 'proposal' or (coalesce(new.payload->>'type','') not in ('swap','pickup')
    and not (new.payload->>'type' = 'exception' and new.payload->>'status' in ('declined','withdrawn'))))
execute function tw_private.validate_record();
create trigger validate_pickup before insert or update on tw_private.records for each row
when (new.kind = 'proposal' and new.payload->>'type' = 'pickup') execute function tw_private.validate_pickup();

create or replace function tw_private.preserve_swap_children() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    if exists(select 1 from tw_private.families where id=old.family_id) and exists (
        select 1 from tw_private.records where family_id=old.family_id and kind='proposal'
        and payload->>'type' in ('swap','pickup') and (payload->>'childIDs')::jsonb ? old.id::text
    ) then raise exception 'This child has family history'; end if;
    return old;
end $$;
-- A departing parent cannot respond to the pending transfer. Release its dates
-- as part of the same membership change, retaining the submitted receipt.
create or replace function tw_private.close_departed_swaps() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    update tw_private.records set payload=jsonb_set(payload,'{status}','"withdrawn"'), revision=revision+1
      where family_id = new.family_id and kind = 'proposal'
        and payload->>'type' in ('swap','exception','pickup') and payload->>'status' = 'pending';
    return new;
end $$;
revoke all on function tw_private.request_dates(jsonb),tw_private.stamp_schedule_request(),tw_private.validate_pickup()
from public, anon, authenticated;
