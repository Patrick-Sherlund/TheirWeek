-- A handoff proposal remains one immutable set of terms, one receipt, and one
-- calendar revision. An optional array records the precise change for each night
-- and child. Only approved rows participate in the effective calendar.
create function tw_private.handoff_nights(p jsonb) returns jsonb
language sql immutable set search_path='' as $$
    select case when p->>'type'='handoff' then coalesce((p->>'overnightChanges')::jsonb,'[]'::jsonb)
                else '[]'::jsonb end
$$;
create index approved_handoff_nights on tw_private.records(family_id)
where kind='proposal' and payload->>'type'='handoff' and payload->>'status'='approved'
    and payload ? 'overnightChanges';

-- Transport occurrences remain anchored to their structural (cycle/swap)
-- boundary. Their dates and actors may already have accepted amendments.
alter function tw_private.approved_overnight(uuid,uuid,date) rename to structural_overnight;

create function tw_private.approved_overnight(fid uuid, child uuid, night date) returns uuid
language sql stable set search_path='' as $$
    select effective.owner from (
        select (r.payload->>'baseRevision')::bigint as revision,
            tw_private.structural_overnight(fid, child, night) as owner
        from tw_private.overnight_rule(fid,child,night) r where r.id is not null
        union all
        select (r.payload->>'baseRevision')::bigint, (n->>'proposed')::uuid
        from tw_private.records r cross join lateral jsonb_array_elements(tw_private.handoff_nights(r.payload)) n
        where r.family_id=fid and r.kind='proposal' and r.payload->>'type'='handoff'
            and r.payload->>'status'='approved' and r.payload ? 'overnightChanges'
            and n->>'date'=night::text and n->>'childID'=child::text
    ) effective order by effective.revision desc limit 1
$$;

create or replace function tw_private.agreed_handoff(fid uuid, child uuid, anchor_day date, ref uuid) returns jsonb
language plpgsql stable set search_path='' as $$
declare
    origin tw_private.records; winning tw_private.records; prior_rule tw_private.records; overlay tw_private.records;
    c jsonb; current_owner uuid; previous_owner uuid; transfer_source uuid;
    actor uuid; direction text; transfer_location text; minute text;
    handoff_zone text; first_pickup boolean; effective_date text := anchor_day::text;
begin
    select * into origin from tw_private.records where id=ref and family_id=fid and kind='proposal' and payload->>'status'='approved';
    if not found then return null; end if;
    select time_zone into handoff_zone from tw_private.families where id=fid;
    current_owner := tw_private.structural_overnight(fid,child,anchor_day);
    if origin.payload->>'type' = 'pickup' then
        if origin.payload->>'start' <> anchor_day::text or
           not coalesce((origin.payload->>'childIDs')::jsonb,jsonb_build_array(origin.payload->>'child')) ? child::text then return null; end if;
        if exists (select 1 from tw_private.records r where r.family_id=fid and r.kind='proposal' and r.payload->>'type'='pickup'
              and r.payload->>'status'='approved' and r.payload->>'start'=anchor_day::text
              and coalesce((r.payload->>'childIDs')::jsonb,jsonb_build_array(r.payload->>'child')) ? child::text
              and (r.payload->>'baseRevision')::bigint>(origin.payload->>'baseRevision')::bigint) then return null; end if;
        actor := (origin.payload->>'replacement')::uuid;
        current_owner := coalesce(tw_private.approved_overnight(fid,child,anchor_day),actor);
        direction := 'pickup'; minute := origin.payload->>'pickupMinute'; transfer_location := origin.payload->>'location';
    else
        winning := tw_private.overnight_rule(fid,child,anchor_day);
        if winning.id is distinct from ref or winning.payload->>'type' not in ('cycle','swap') or current_owner is null then return null; end if;
        select (r.payload->>'cycle')::jsonb into c from tw_private.records r where r.family_id=fid and r.kind='proposal'
          and r.payload->>'type'='cycle' and r.payload->>'status'='approved' and r.payload->>'child'=child::text
          and r.payload->>'start'<=anchor_day::text order by (r.payload->>'baseRevision')::bigint desc,r.id limit 1;
        handoff_zone := coalesce(c->>'zoneID',handoff_zone);
        prior_rule := tw_private.overnight_rule(fid,child,anchor_day-1);
        previous_owner := tw_private.structural_overnight(fid,child,anchor_day-1);
        if previous_owner is distinct from current_owner then transfer_source := previous_owner; end if;
        first_pickup := c->>'anchor'=anchor_day::text and c->>'initialPickupMinute' is not null
                        and tw_private.cycle_overnight(c,anchor_day)=current_owner;
        if first_pickup then
            minute := c->>'initialPickupMinute'; transfer_location := c->>'initialPickupLocation';
        elsif transfer_source is not null and (c->>'handoffMinute' is not null or c->>'handlingParentID' is not null) then
            minute := c->>'handoffMinute'; transfer_location := c->>'handoffLocation';
        else return null;
        end if;
        actor := coalesce((c->>'handlingParentID')::uuid,current_owner);
        direction := case when transfer_source=actor then 'dropoff' else 'pickup' end;
    end if;

    select * into overlay from tw_private.records r where r.family_id=fid and r.kind='proposal'
        and r.payload->>'type'='handoff' and r.payload->>'status'='approved'
        and r.payload->>'occurrenceDate'=anchor_day::text and (r.payload->>'occurrenceRefs')::jsonb->>child::text=ref::text
        and r.payload->>'direction'=direction and r.payload->>'destination'=current_owner::text
        and r.payload->>'source' is not distinct from transfer_source::text
        order by (r.payload->>'baseRevision')::bigint desc,r.id limit 1;
    if found then
        effective_date := overlay.payload->>'start'; minute := overlay.payload->>'pickupMinute';
        transfer_location := overlay.payload->>'location'; actor := (overlay.payload->>'replacement')::uuid;
    end if;
    return jsonb_strip_nulls(jsonb_build_object(
        'currentDate',effective_date,'currentActor',actor,'currentMinute',minute,
        'currentLocation',nullif(btrim(transfer_location),''),
        'source',transfer_source,'destination',current_owner,'direction',direction,'handoffZone',handoff_zone,
        'groupID',case when origin.payload->>'type'='pickup' then ref::text
                       when first_pickup then 'initial' else 'transition' end ||
            case when origin.payload->>'type'='swap' then '|incoming:' || origin.id::text else '' end ||
            case when prior_rule.payload->>'type'='swap' then '|outgoing:' || prior_rule.id::text else '' end));
end $$;


-- Enumerate agreed physical occurrences for a child on the displayed day,
-- including arrivals moved from a different anchor and independent pickups.
create function tw_private.day_handoffs(fid uuid, child uuid, d date)
returns table(anchor date,ref uuid,independent boolean,details jsonb)
language sql stable set search_path='' as $$
    with candidates(anchor,ref) as (
        select d,(tw_private.overnight_rule(fid,child,d)).id
        union
        select d,r.id from tw_private.records r where r.family_id=fid and r.kind='proposal'
            and r.payload->>'status'='approved' and r.payload->>'type'='pickup' and r.payload->>'start'=d::text
        union
        select tw_private.day_key(r.payload->>'occurrenceDate'), ((r.payload->>'occurrenceRefs')::jsonb->>child::text)::uuid
        from tw_private.records r where r.family_id=fid and r.kind='proposal' and r.payload->>'type'='handoff'
            and r.payload->>'status'='approved' and r.payload->>'start'=d::text
            and (r.payload->>'occurrenceRefs')::jsonb ? child::text
    )
    select c.anchor,c.ref,r.payload->>'type'='pickup',h.details from candidates c
    join tw_private.records r on r.id=c.ref
    cross join lateral (select tw_private.agreed_handoff(fid,child,c.anchor,c.ref) as details) h
    where h.details->>'currentDate'=d::text
$$;

create function tw_private.handoff_description(h jsonb) returns text
language sql immutable set search_path='' as $$
    select replace(h->>'direction','dropoff','drop-off') || ' on ' || (h->>'currentDate')
        || coalesce(' at ' || to_char(make_interval(mins=>(h->>'currentMinute')::int),'HH24:MI'),'')
$$;

create or replace function tw_private.validate_handoff() returns trigger
language plpgsql security definer set search_path='' as $$
declare
    p jsonb := new.payload; ids jsonb; refs jsonb; child text; ref uuid;
    original jsonb; current_group jsonb; previous_group jsonb; snapshot jsonb;
    anchor_day date; agreed_day date; proposed_day date; retained_parent uuid; proposed_local timestamp;
    supplied jsonb := tw_private.handoff_nights(p); expected jsonb := '[]'; owner uuid;
    other record; candidate_date date; earlier_date date; later_date date; day_min int; day_max int;
    other_min int; subsequent_transfer jsonb; before_pickup jsonb; after_pickup jsonb;
    independent boolean; changed_slot boolean;
begin
    if tg_op='UPDATE' and (old.payload->>'status'='approved' or p->>'status' in ('declined','withdrawn')) then return new; end if;
    if jsonb_typeof(supplied) is distinct from 'array' or
       (p ? 'overnightChanges' and supplied = '[]'::jsonb) then
        raise exception 'Review the overnight changes and send the request again.';
    end if;
    ids := (p->>'childIDs')::jsonb; refs := (p->>'occurrenceRefs')::jsonb;
    if jsonb_typeof(ids) is distinct from 'array' or jsonb_typeof(refs) is distinct from 'object'
       or jsonb_array_length(ids)=0 or ids->>0 is distinct from p->>'child'
       or not refs ?& array(select jsonb_array_elements_text(ids))
       or (select count(*) from jsonb_object_keys(refs)) <> jsonb_array_length(ids)
       or exists(select 1 from jsonb_array_elements_text(ids) c(id) group by id having count(*)>1 or id is null) then
        raise exception 'Choose children on the scheduled handoff';
    end if;
    anchor_day := tw_private.day_key(p->>'occurrenceDate');
    agreed_day := tw_private.day_key(p->>'currentDate'); proposed_day := tw_private.day_key(p->>'start');
    if not exists (select 1 from tw_private.members m where m.family_id=new.family_id and m.ended_at is null
            and m.user_id=(p->>'replacement')::uuid)
       or (p->>'replacement')::uuid::text is distinct from p->>'replacement'
       or p->>'replacement' = (case when p->>'direction'='dropoff' then p->>'destination' else p->>'source' end) then
        raise exception 'Choose an eligible adult in this family';
    end if;
    if p ? 'pickupMinute' and (p->>'pickupMinute' !~ '^([0-9]|[1-9][0-9]{1,3})$' or (p->>'pickupMinute')::int>=1440) then
        raise exception 'Choose a valid handoff time';
    end if;
    if p ? 'location' and (p->>'location' is distinct from nullif(btrim(p->>'location'),'')) then
        raise exception 'Choose a valid handoff location';
    end if;
    if agreed_day=proposed_day and p->>'currentActor' is not distinct from p->>'replacement'
        and p->>'currentMinute' is not distinct from p->>'pickupMinute'
        and p->>'currentLocation' is not distinct from p->>'location' then
        raise exception 'Change at least one handoff detail';
    end if;
    snapshot := jsonb_strip_nulls(jsonb_build_object('currentDate',p->>'currentDate','currentActor',p->>'currentActor',
        'currentMinute',p->>'currentMinute','currentLocation',p->>'currentLocation','direction',p->>'direction',
        'source',p->>'source','destination',p->>'destination','handoffZone',p->>'handoffZone'));
    for child in select jsonb_array_elements_text(ids) loop
        perform tw_private.check_child(new.family_id,child);
        ref := (refs->>child)::uuid;
        if child is distinct from child::uuid::text or ref::text is distinct from refs->>child then
            raise exception 'Choose children on the scheduled handoff';
        end if;
        original := tw_private.agreed_handoff(new.family_id,child::uuid,anchor_day,ref);
        if original is null or (original - array['groupID','overrideID']) is distinct from snapshot then
            raise exception 'The agreed handoff changed. Review its current details.' using errcode='40001';
        end if;
        if p ? 'pickupMinute' and (agreed_day<>proposed_day or p->>'currentMinute' is distinct from p->>'pickupMinute') then
            proposed_local := proposed_day::timestamp + make_interval(mins => (p->>'pickupMinute')::integer);
            if ((proposed_local at time zone (original->>'handoffZone')) at time zone (original->>'handoffZone')) <> proposed_local then
                raise exception 'This time does not occur on the proposed date. Choose another time.';
            end if;
        end if;
        current_group := jsonb_build_array(original->>'groupID',original->>'overrideID');
        if previous_group is not null and current_group <> previous_group then
            raise exception 'Choose children on the same handoff';
        end if;
        previous_group := current_group;
        select payload->>'type'='pickup' into independent from tw_private.records where id=ref;
        earlier_date := least(agreed_day,proposed_day);
        later_date := greatest(agreed_day,proposed_day);
        subsequent_transfer := null;
        changed_slot := agreed_day<>proposed_day or p->>'currentMinute' is distinct from p->>'pickupMinute';
        -- A transport move can pass an independent errand. A move through a
        -- different care boundary would exchange the order of two stays.
        for candidate_date in select proposed_day where independent
            union all select earlier_date+i from generate_series(0,case when independent then -1 else later_date-earlier_date end) i loop
            if not independent and agreed_day<>proposed_day then
                owner:=tw_private.approved_overnight(new.family_id,child::uuid,candidate_date);
                if owner is null then
                    raise exception 'There is no agreed overnight on %. Review the schedule.', candidate_date using errcode='40001';
                end if;
            end if;
            day_min := case when earlier_date=later_date then least(coalesce((p->>'currentMinute')::int,0),coalesce((p->>'pickupMinute')::int,0))
                        when candidate_date<>earlier_date then 0
                        when earlier_date=agreed_day then coalesce((p->>'currentMinute')::int,0)
                        else coalesce((p->>'pickupMinute')::int,0) end;
            day_max := case when earlier_date=later_date then greatest(coalesce((p->>'currentMinute')::int,1439),coalesce((p->>'pickupMinute')::int,1439))
                        when candidate_date<>later_date then 1439
                        when later_date=proposed_day then coalesce((p->>'pickupMinute')::int,1439)
                        else coalesce((p->>'currentMinute')::int,1439) end;
            before_pickup:=null;
            after_pickup:=null;
            for other in select * from tw_private.day_handoffs(new.family_id,child::uuid,candidate_date) h(other_anchor,other_ref,independent,details)
                where (h.other_anchor,h.other_ref)<>(anchor_day,ref)
                order by (h.details->>'currentMinute')::int,h.other_anchor,h.other_ref loop
                other_min := (other.details->>'currentMinute')::int;
                if candidate_date=proposed_day and other_min=(p->>'pickupMinute')::int and
                    other.details->>'currentActor'<>p->>'replacement' then
                    raise exception 'The agreed % has a different adult at that time.',
                        tw_private.handoff_description(other.details) using errcode='40001';
                end if;
                if not independent and not other.independent and changed_slot
                    and (other_min is null or other_min between day_min and day_max) then
                    raise exception 'This move crosses the agreed %. Review that handoff.', tw_private.handoff_description(other.details)
                        using errcode='40001';
                end if;
                if not other.independent and candidate_date=proposed_day then
                    if other_min<(p->>'pickupMinute')::int then before_pickup:=other.details; end if;
                    if other_min>(p->>'pickupMinute')::int and after_pickup is null then after_pickup:=other.details; end if;
                end if;
                if not other.independent and candidate_date=proposed_day and other_min>(p->>'pickupMinute')::int
                   and other.details->>'destination'=owner::text then
                    subsequent_transfer := other.details;
                end if;
            end loop;
            if not independent and changed_slot and
               ((before_pickup->>'destination')<>(original->>'source') or (after_pickup->>'source')<>(original->>'destination')) then
                raise exception 'The proposed handoff conflicts with the agreed %.',
                    tw_private.handoff_description(case when before_pickup->>'destination'<>original->>'source' then before_pickup
                         else after_pickup end) using errcode='40001';
            end if;
            if independent or candidate_date=later_date then continue; end if;
            retained_parent := case when proposed_day>agreed_day then coalesce((original->>'source')::uuid,
                                  tw_private.approved_overnight(new.family_id,child::uuid,anchor_day-1))
                                  else (original->>'destination')::uuid end;
            if retained_parent is null then
                raise exception 'Review the caregiver before this handoff on %.', candidate_date using errcode='40001';
            end if;
            if owner<>retained_parent then
                if jsonb_array_length(expected)>=jsonb_array_length(supplied) then
                    raise exception 'The % overnight would change. Review the affected nights.', candidate_date using errcode='40001';
                end if;
                expected := expected || jsonb_build_array(jsonb_build_object('childID',child,'date',candidate_date,
                    'current',owner,'proposed',retained_parent));
            end if;
        end loop;
        if not independent and proposed_day>agreed_day and
            tw_private.approved_overnight(new.family_id,child::uuid,proposed_day) is distinct from (original->>'destination')::uuid then
            if subsequent_transfer is not null then
                raise exception 'The agreed % transfers care before that overnight. Review the proposed date.',
                    tw_private.handoff_description(subsequent_transfer) using errcode='40001';
            end if;
            raise exception 'The new date crosses another agreed overnight assignment on %.',proposed_day using errcode='40001';
        end if;
    end loop;
    -- Compare complete rows, including object shape and duplicate count.
    if jsonb_array_length(supplied)<>jsonb_array_length(expected) or not (supplied @> expected and expected @> supplied) then
        raise exception 'The overnight changes differ from the agreed schedule. Review all affected nights.' using errcode='40001';
    end if;
    return new;
end $$;


-- Existing standalone requests retain their established reservation semantics.
-- A combined request reserves each overnight only for its own child, plus its
-- handoff endpoints. Independent equal-time occurrences keep distinct IDs.
create function tw_private.handoff_night_dates(p jsonb, child text)
returns datemultirange language sql immutable set search_path='' as $$
    select coalesce(range_agg(daterange(tw_private.day_key(n->>'date'),tw_private.day_key(n->>'date'),'[]')),'{}'::datemultirange)
    from jsonb_array_elements(tw_private.handoff_nights(p)) n where child is null or n->>'childID'=child
$$;
alter function tw_private.request_dates(jsonb) rename to request_base_dates;
create function tw_private.request_dates(p jsonb) returns datemultirange language sql immutable set search_path='' as $$
    select tw_private.request_base_dates(p) + case when p->>'type'='handoff' then tw_private.handoff_night_dates(p,null)
                                                  else '{}'::datemultirange end
$$;
create function tw_private.reservation_dates(a jsonb,b jsonb) returns datemultirange
language plpgsql immutable set search_path='' as $$
declare
    dates_a datemultirange:=tw_private.request_base_dates(a);
    dates_b datemultirange:=tw_private.request_base_dates(b);
    result datemultirange:='{}'; nights_a datemultirange; nights_b datemultirange; child text;
begin
    if a->>'type'<>'handoff' and b->>'type'<>'handoff' then return dates_a*dates_b; end if;
    for child in select c.id from jsonb_array_elements_text(coalesce((a->>'childIDs')::jsonb,jsonb_build_array(a->>'child'))) c(id)
        where coalesce((b->>'childIDs')::jsonb,jsonb_build_array(b->>'child')) ? c.id loop
        nights_a:=tw_private.handoff_night_dates(a,child);
        nights_b:=tw_private.handoff_night_dates(b,child);
        if a->>'type'='handoff' and b->>'type'='handoff' then
            if a->>'occurrenceDate'=b->>'occurrenceDate' and (a->>'occurrenceRefs')::jsonb->>child=(b->>'occurrenceRefs')::jsonb->>child then
                result:=result+(dates_a*dates_b);
            end if;
            result:=result+(nights_a*(dates_b+nights_b))+(dates_a*nights_b);
        else
            result:=result+((dates_a+nights_a)*(dates_b+nights_b));
        end if;
    end loop;
    return result;
end $$;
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
    if status is null or data->>'type' is null or data->>'type' not in ('cycle', 'exception', 'swap', 'pickup', 'handoff') then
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

    if (status = 'pending' or (status = 'approved' and data->>'type' = 'handoff')) and data->>'type' in ('swap', 'exception', 'pickup', 'handoff') then
        -- put_record owns the family row lock (before its idempotency/revision checks).
        -- All commands for either parent therefore inspect the preceding committed state.
        requested := tw_private.request_dates(data);
        select r.id, lower(tw_private.reservation_dates(data,r.payload))
          into conflict_id, conflict_day
          from tw_private.records r
          where r.family_id = f.id and r.id is distinct from old.id
            and r.kind = 'proposal' and r.payload->>'status' = 'pending'
            and r.payload->>'type' in ('swap', 'exception', 'pickup', 'handoff')
            and requested && tw_private.request_dates(r.payload)
            and tw_private.reservation_dates(data,r.payload) <> '{}'::datemultirange
          order by 2, r.created_at, r.id limit 1;
        if found then
            raise exception 'A pending schedule request already reserves %.', to_char(conflict_day, 'YYYY-MM-DD')
                using errcode = 'PT409', detail = conflict_id::text;
        end if;
    end if;
    if status in ('pending','approved') and data->>'baseRevision' is distinct from f.schedule_revision::text then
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


-- Clients which cannot review both parts never receive a pending combined
-- decision as a pickup-only request. On an old client, a parent must update
-- to display accepted combined terms; returning a stale custody plan is unsafe.
alter function public.sync_family_window_v2(uuid,text) rename to sync_family_window_v3;
create function tw_private.before_combined_review(rows jsonb) returns jsonb
language plpgsql immutable set search_path='' as $$
begin
    if exists(select 1 from jsonb_array_elements(rows) r where r->>'kind'='proposal' and r->'payload'->>'type'='handoff'
        and r->'payload' ? 'overnightChanges' and r->'payload'->>'status'='approved') then
        raise exception 'Update TheirWeek to see the agreed pickup and overnight changes.' using errcode='PT426';
    end if;
    return (select coalesce(jsonb_agg(r order by seq),'[]')
        from jsonb_array_elements(rows) with ordinality entry(r,seq)
        where not (r->>'kind'='proposal' and r->'payload'->>'type'='handoff' and r->'payload' ? 'overnightChanges'));
end $$;
create function public.sync_family_window_v2(p_family_id uuid,p_known_version text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb:=public.sync_family_window_v3(p_family_id,p_known_version);
begin
    if result ? 'records' then
        result:=jsonb_set(result,'{records}',tw_private.before_combined_review(result->'records'));
    end if;
    return result;
end $$;

-- The oldest list and snapshot endpoints already sanitize all handoffs.
alter function tw_private.legacy_handoff_records(jsonb) rename to pre_occurrence_records;
create function tw_private.legacy_handoff_records(rows jsonb) returns jsonb language sql immutable set search_path='' as $$
    select tw_private.pre_occurrence_records(tw_private.before_combined_review(rows))
$$;

revoke all on function tw_private.approved_overnight(uuid,uuid,date),tw_private.handoff_nights(jsonb),tw_private.handoff_description(jsonb),
    tw_private.day_handoffs(uuid,uuid,date),tw_private.handoff_night_dates(jsonb,text),tw_private.request_dates(jsonb),
    tw_private.reservation_dates(jsonb,jsonb),tw_private.before_combined_review(jsonb),tw_private.legacy_handoff_records(jsonb),
    public.sync_family_window_v2(uuid,text) from public,anon,authenticated;
grant execute on function public.sync_family_window_v2(uuid,text) to authenticated;
