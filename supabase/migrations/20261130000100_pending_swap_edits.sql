-- Sender edits use put_record's existing family lock, operation receipt and
-- expected revision. Keep the grouped initial-review gate in check_proposal.
create or replace function tw_private.check_proposal_without_initial_review(f tw_private.families, m tw_private.members,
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
    if status is null or data->>'type' is null or data->>'type' not in ('cycle', 'exception', 'swap', 'pickup', 'handoff', 'overnight') then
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
                if old.payload->>'type' = 'swap' and data->>'type' = 'swap' then
                    if old.payload ? 'recipient' and not exists (
                        select 1 from tw_private.members reviewer where reviewer.family_id = f.id
                        and reviewer.role = 'parent' and reviewer.ended_at is null
                        and reviewer.user_id <> m.user_id and reviewer.user_id::text = old.payload->>'recipient'
                    ) then
                        raise exception 'The reviewing parent is no longer available' using errcode = '42501';
                    end if;
                    -- The reservation check below excludes this ID. validate_swap verifies
                    -- both new sets of nights against every selected child's agreed schedule.
                elsif old.payload->>'type' = 'cycle' and data->>'type' = 'cycle'
                   and data->>'child' is not distinct from old.payload->>'child' then
                    if data->>'baseRevision' is distinct from old.payload->>'baseRevision'
                       or data->>'baseRevision' is distinct from f.schedule_revision::text then
                        raise exception 'Calendar has changed' using errcode = '40001';
                    end if;
                else
                    raise exception 'This request cannot be amended by its sender' using errcode = '42501';
                end if;
            elsif (old.payload->>'type'='overnight' or data->>'type'='overnight') and old.payload->>'type' is distinct from data->>'type' then
                raise exception 'Review the overnight terms for this counterproposal.';
            elsif (old.payload->>'type' = 'handoff' or data->>'type' = 'handoff') and
                (data->>'type' is distinct from old.payload->>'type' or
                 data->>'occurrenceDate' is distinct from old.payload->>'occurrenceDate' or
                 data->>'direction' is distinct from old.payload->>'direction' or
                 exists(select 1 from jsonb_each_text((data->>'occurrenceRefs')::jsonb) ref
                       where (old.payload->>'occurrenceRefs')::jsonb->>ref.key is distinct from ref.value)) then
                raise exception 'Choose the originally requested handoff for this counterproposal';
            elsif old.payload ? 'recipient' and old.payload->>'recipient' <> actor_key then
                raise exception 'Invalid counterproposal actor' using errcode = '42501';
            end if;
        else
            raise exception 'Invalid decision';
        end if;
    end if;

    if (status = 'pending' or (status = 'approved' and data->>'type' in ('handoff','overnight'))) and data->>'type' in ('swap', 'exception', 'pickup', 'handoff', 'overnight') then
        -- put_record owns the family row lock (before its idempotency/revision checks).
        -- All commands for either parent therefore inspect the preceding committed state.
        requested := tw_private.request_dates(data);
        select r.id, lower(tw_private.reservation_dates(data,r.payload))
          into conflict_id, conflict_day
          from tw_private.records r
          where r.family_id = f.id and r.id is distinct from old.id
            and r.kind = 'proposal' and r.payload->>'status' = 'pending'
            and r.payload->>'type' in ('swap', 'exception', 'pickup', 'handoff', 'overnight')
            and (requested && tw_private.request_dates(r.payload) or
                 (data->>'type'='handoff' and r.payload->>'type'='overnight') or
                 (data->>'type'='overnight' and r.payload->>'type'='handoff'))
            and tw_private.reservation_dates(data,r.payload) <> '{}'::datemultirange
          order by 2, r.created_at, r.id limit 1;
        if found then
            raise exception 'A pending schedule request already reserves %.', to_char(conflict_day, 'YYYY-MM-DD')
                using errcode = 'PT409', detail = conflict_id::text;
        end if;
    end if;
    if data->>'type'='overnight' and status in ('pending','approved') and
        (data->>'baseRevision' is null or data->>'baseRevision' !~ '^[0-9]+$' or (data->>'baseRevision')::bigint>f.schedule_revision) then
        raise exception 'Invalid calendar revision';
    end if;
    if data->>'type'<>'overnight' and status in ('pending','approved') and data->>'baseRevision' is distinct from f.schedule_revision::text then
        if data->>'type'='handoff' and data ? 'overnightChanges' then
            raise exception 'The agreed schedule has changed. Reopen the handoff and review its affected nights.' using errcode='40001';
        end if;
        raise exception 'Calendar has changed';
    end if;
    if status = 'approved' then
        update tw_private.families set schedule_revision = schedule_revision + 1 where id = f.id;
    end if;
end
$$;

-- Preserve the stored sent date on same-sender edits. A counter starts a new offer.
create or replace function tw_private.stamp_schedule_request() returns trigger
language plpgsql security definer set search_path = '' as $$
declare receiver uuid;
begin
    if (tg_op = 'UPDATE' and old.payload->>'status' <> 'pending') or (tg_op = 'INSERT' and new.payload->>'status' <> 'pending') then return new; end if;
    new.payload := new.payload - array['recipient', 'submittedAt'];
    if tg_op = 'INSERT' or (new.payload->>'status' = 'pending'
        and not (new.payload->>'type' = 'swap' and old.payload->>'type' = 'swap'
                 and new.payload->>'proposer' = old.payload->>'proposer')
        and (new.payload - 'baseRevision') is distinct from (old.payload - array['recipient','submittedAt','baseRevision'])) then
        select user_id into strict receiver from tw_private.members
          where family_id = new.family_id and role = 'parent' and ended_at is null
            and user_id <> (new.payload->>'proposer')::uuid;
        new.payload := new.payload || jsonb_build_object('recipient', receiver::text,
            'submittedAt', to_char(statement_timestamp() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
    else
        if old.payload ? 'recipient' then new.payload := new.payload || jsonb_build_object('recipient',old.payload->>'recipient'); end if;
        if old.payload ? 'submittedAt' then
            new.payload := new.payload || jsonb_build_object('submittedAt',old.payload->>'submittedAt');
        elsif old.payload->>'type' = 'swap' and new.payload->>'type' = 'swap'
              and new.payload->>'status' = 'pending' and new.payload->>'proposer' = old.payload->>'proposer'
              and old.revision = 1 and old.author::text = old.payload->>'proposer' then
            -- First-version legacy offers used created_at. A later legacy version
            -- may have changed senders, so its original sent date is unknown.
            new.payload := new.payload || jsonb_build_object('submittedAt',
                to_char(old.created_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
        end if;
    end if;
    return new;
end
$$;
