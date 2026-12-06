create or replace function tw_private.record_json(r tw_private.records,m tw_private.members) returns jsonb language sql stable set search_path='' as $$
    select jsonb_build_object('id',r.id,'family_id',r.family_id,'author',r.author,'kind',r.kind,'payload',r.payload,
        'revision',r.revision,'created_at',r.created_at,'recipients',case when m.role='parent' then
            (select coalesce(jsonb_agg(v.user_id order by v.user_id),'[]') from tw_private.members v where v.id=any(r.recipients) and v.ended_at is null)
            else '[]'::jsonb end)
        || coalesce((select jsonb_build_object('author_display_name', n.display_name)
                || case when m.role = 'parent' then jsonb_build_object('author_membership_id', a.id) else '{}'::jsonb end
            from tw_private.members a join tw_private.update_author_names n on n.record_id = r.id where r.kind in ('meal','school','story')
                and a.id = r.author_membership and a.family_id = r.family_id and a.user_id = r.author), '{}'::jsonb)
        || coalesce((select jsonb_build_object('custody_setup_id', i.batch_id)
            from tw_private.custody_setup_items i where i.record_id=r.id and r.payload->>'status'='approved'), '{}'::jsonb)
        || case when r.published_at is not null then jsonb_build_object('published_at', r.published_at) else '{}'::jsonb end
        || case when r.resolved_at is not null then jsonb_build_object('resolved_at', r.resolved_at) else '{}'::jsonb end
        || coalesce((select jsonb_build_object('variants',a.variants) from tw_private.assets a
            where a.record_id=r.id and a.family_id=r.family_id and a.state='attached'),'{}'::jsonb)
$$;

create or replace function tw_private.request_dates(p jsonb) returns datemultirange
language sql immutable set search_path = '' as $$
    select case p->>'type'
        when 'swap' then (
            select range_agg(daterange(day, day, '[]'))
            from (select tw_private.day_key(value) as day
                  from jsonb_array_elements_text(tw_private.swap_leg(p, false) || tw_private.swap_leg(p, true))) nights
        )
        when 'exception' then datemultirange(daterange(tw_private.day_key(p->>'start'), tw_private.day_key(p->>'end'), '[]'))
        when 'handoff' then datemultirange(
            daterange(tw_private.day_key(p->>'currentDate'),tw_private.day_key(p->>'currentDate'),'[]'),
            daterange(tw_private.day_key(p->>'start'),tw_private.day_key(p->>'start'),'[]'))
        when 'pickup' then datemultirange(daterange(tw_private.day_key(p->>'start'), tw_private.day_key(p->>'start'), '[]'))
        else '{}'::datemultirange
    end
$$;

-- Legacy requests keep their existing reservation policy. An occurrence change
-- reserves the affected children and physical occurrence only; an overnight
-- request for an affected child still needs the agreed handoff for those dates.
create function tw_private.same_request_scope(a jsonb, b jsonb) returns boolean
language sql immutable set search_path='' as $$
    select case
        when a->>'type' <> 'handoff' and b->>'type' <> 'handoff' then true
        when a->>'type' = 'handoff' and b->>'type' = 'handoff' then
            a->>'occurrenceDate' = b->>'occurrenceDate' and exists (
                select 1 from jsonb_each_text((a->>'occurrenceRefs')::jsonb) ref
                where (b->>'occurrenceRefs')::jsonb->>ref.key = ref.value)
        else exists (
            select 1 from jsonb_array_elements_text(coalesce((a->>'childIDs')::jsonb,jsonb_build_array(a->>'child'))) c(id)
            where coalesce((b->>'childIDs')::jsonb,jsonb_build_array(b->>'child')) ? c.id)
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
        select r.id, lower(requested * tw_private.request_dates(r.payload))
          into conflict_id, conflict_day
          from tw_private.records r
          where r.family_id = f.id and r.id is distinct from old.id
            and r.kind = 'proposal' and r.payload->>'status' = 'pending'
            and r.payload->>'type' in ('swap', 'exception', 'pickup', 'handoff')
            and requested && tw_private.request_dates(r.payload)
            and tw_private.same_request_scope(data,r.payload)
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

create or replace function tw_private.preserve_swap_children() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    if exists(select 1 from tw_private.families where id=old.family_id) and exists (
        select 1 from tw_private.records where family_id=old.family_id and kind='proposal'
        and payload->>'type' in ('swap','pickup','handoff') and (payload->>'childIDs')::jsonb ? old.id::text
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
        and payload->>'type' in ('swap','exception','pickup','handoff') and payload->>'status' = 'pending';
    return new;
end $$;

drop trigger validate_fields on tw_private.records;
create trigger validate_fields before insert or update on tw_private.records for each row
when (new.kind <> 'proposal' or (coalesce(new.payload->>'type','') not in ('swap','pickup','handoff')
    and not (new.payload->>'type' = 'exception' and new.payload->>'status' in ('declined','withdrawn'))))
execute function tw_private.validate_record();

-- Use the same winning rule for overnight ownership and for its occurrence ID.
create function tw_private.overnight_rule(fid uuid, child uuid, night date) returns tw_private.records
language sql stable set search_path='' as $$
    select r from tw_private.records r where r.family_id=fid and r.kind='proposal'
      and r.payload->>'status'='approved'
      and case r.payload->>'type'
          when 'cycle' then r.payload->>'child'=child::text and r.payload->>'start'<=night::text
          when 'exception' then r.payload->>'child'=child::text and night::text between r.payload->>'start' and r.payload->>'end'
          when 'swap' then (r.payload->>'childIDs')::jsonb ? child::text and
              (tw_private.swap_leg(r.payload,false) ? night::text or tw_private.swap_leg(r.payload,true) ? night::text)
          else false end
    order by (r.payload->>'baseRevision')::bigint desc, r.id limit 1
$$;

create or replace function tw_private.approved_overnight(fid uuid, child uuid, night date) returns uuid
language sql stable set search_path='' as $$
    select case p->>'type'
        when 'cycle' then tw_private.cycle_overnight((p->>'cycle')::jsonb, night)
        when 'swap' then (case when tw_private.swap_leg(p,false) ? night::text then p->>'replacement'
                              else p->>'returnReplacement' end)::uuid
        else (p->>'replacement')::uuid end
    from (select (tw_private.overnight_rule(fid,child,night)).payload as p) r
$$;

-- Rebuild an individual child's occurrence from the approved agreement. An
-- occurrence key stays anchored to its original rule even after an accepted move.
create function tw_private.agreed_handoff(fid uuid, child uuid, anchor_day date, ref uuid) returns jsonb
language plpgsql stable set search_path='' as $$
declare
    origin tw_private.records; winning tw_private.records; prior_rule tw_private.records; overlay tw_private.records;
    c jsonb; current_owner uuid; previous_owner uuid; transfer_source uuid;
    actor uuid; direction text; transfer_location text; minute text; batch uuid;
    handoff_zone text; first_pickup boolean; effective_date text := anchor_day::text;
begin
    select * into origin from tw_private.records where id=ref and family_id=fid and kind='proposal' and payload->>'status'='approved';
    if not found then return null; end if;
    select time_zone into handoff_zone from tw_private.families where id=fid;
    current_owner := tw_private.approved_overnight(fid,child,anchor_day);
    if origin.payload->>'type' = 'pickup' then
        if origin.payload->>'start' <> anchor_day::text or
           not coalesce((origin.payload->>'childIDs')::jsonb,jsonb_build_array(origin.payload->>'child')) ? child::text then return null; end if;
        if exists (select 1 from tw_private.records r where r.family_id=fid and r.kind='proposal' and r.payload->>'type'='pickup'
              and r.payload->>'status'='approved' and r.payload->>'start'=anchor_day::text
              and coalesce((r.payload->>'childIDs')::jsonb,jsonb_build_array(r.payload->>'child')) ? child::text
              and (r.payload->>'baseRevision')::bigint>(origin.payload->>'baseRevision')::bigint) then return null; end if;
        actor := (origin.payload->>'replacement')::uuid;
        current_owner := coalesce(current_owner,actor);
        direction := 'pickup'; minute := origin.payload->>'pickupMinute'; transfer_location := origin.payload->>'location';
    else
        winning := tw_private.overnight_rule(fid,child,anchor_day);
        if winning.id is distinct from ref or winning.payload->>'type' not in ('cycle','swap') or current_owner is null then return null; end if;
        select (r.payload->>'cycle')::jsonb into c from tw_private.records r where r.family_id=fid and r.kind='proposal'
          and r.payload->>'type'='cycle' and r.payload->>'status'='approved' and r.payload->>'child'=child::text
          and r.payload->>'start'<=anchor_day::text order by (r.payload->>'baseRevision')::bigint desc,r.id limit 1;
        handoff_zone := coalesce(c->>'zoneID',handoff_zone);
        prior_rule := tw_private.overnight_rule(fid,child,anchor_day-1);
        previous_owner := tw_private.approved_overnight(fid,child,anchor_day-1);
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
        if origin.payload->>'custodySetupMode' is distinct from 'separate' then
            select batch_id into batch from tw_private.custody_setup_items where record_id=origin.id;
        end if;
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
        'groupID',coalesce(batch,ref)::text ||
            case when batch is not null and origin.payload->>'custodySetupMode' is null then '|' || c::text else '' end ||
            case when prior_rule.payload->>'type'='swap' then '|' || prior_rule.id::text else '' end,
        'overrideID',overlay.id));
end $$;

create function tw_private.validate_handoff() returns trigger
language plpgsql security definer set search_path='' as $$
declare
    p jsonb := new.payload; ids jsonb; refs jsonb; child text; ref uuid;
    original jsonb; current_group jsonb; previous_group jsonb; snapshot jsonb;
    anchor_day date; agreed_day date; proposed_day date; changed_night date; retained_parent uuid; proposed_local timestamp;
begin
    if tg_op='UPDATE' and (old.payload->>'status'='approved' or p->>'status' in ('declined','withdrawn')) then return new; end if;
    ids := (p->>'childIDs')::jsonb; refs := (p->>'occurrenceRefs')::jsonb;
    if jsonb_typeof(ids) is distinct from 'array' or jsonb_typeof(refs) is distinct from 'object'
       or jsonb_array_length(ids)=0 or ids->>0 is distinct from p->>'child'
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
        if p ? 'pickupMinute' and exists (
            select 1
            from (
                select proposed_day as anchor, (tw_private.overnight_rule(new.family_id,child::uuid,proposed_day)).id as ref_id
                union
                select proposed_day,r.id from tw_private.records r where r.family_id=new.family_id and r.kind='proposal'
                    and r.payload->>'status'='approved' and r.payload->>'type'='pickup' and r.payload->>'start'=proposed_day::text
                union
                select tw_private.day_key(r.payload->>'occurrenceDate'),((r.payload->>'occurrenceRefs')::jsonb->>child)::uuid
                    from tw_private.records r where r.family_id=new.family_id and r.kind='proposal'
                    and r.payload->>'status'='approved' and r.payload->>'type'='handoff' and r.payload->>'start'=proposed_day::text
            ) candidates
            cross join lateral (select tw_private.agreed_handoff(new.family_id,child::uuid,candidates.anchor,candidates.ref_id) as h) facts
            where candidates.ref_id is not null and (candidates.anchor,candidates.ref_id)<>(anchor_day,ref)
                and facts.h->>'currentDate'=proposed_day::text and facts.h->>'currentMinute'=p->>'pickupMinute'
                and facts.h->>'currentActor' <> p->>'replacement') then
            raise exception 'Another agreed handoff has a different adult at that time.' using errcode='40001';
        end if;
        -- Moving a real change of care leaves the source caring for nights
        -- crossed by a delay, or the destination caring for nights advanced.
        -- An independent, source-less pickup does not transfer overnight care.
        if agreed_day <> proposed_day and (select payload->>'type' from tw_private.records where id=ref)<>'pickup' then
            if tw_private.approved_overnight(new.family_id,child::uuid,proposed_day) is distinct from (original->>'destination')::uuid then
                raise exception 'The proposed handoff crosses an agreed overnight assignment.' using errcode='40001';
            end if;
            retained_parent := case when proposed_day>agreed_day then coalesce((original->>'source')::uuid,
                                  tw_private.approved_overnight(new.family_id,child::uuid,anchor_day-1))
                                  else (original->>'destination')::uuid end;
            changed_night := case when proposed_day>agreed_day then agreed_day else agreed_day-1 end;
            if retained_parent is null or tw_private.approved_overnight(new.family_id,child::uuid,changed_night) is distinct from retained_parent then
                raise exception 'The % overnight would change. Review the nights first.',changed_night using errcode='40001';
            end if;
            for changed_night in select day::date from generate_series(least(agreed_day,proposed_day)::timestamp,
                    (greatest(agreed_day,proposed_day)-1)::timestamp, interval '1 day') n(day) loop
                if retained_parent is null or tw_private.approved_overnight(new.family_id,child::uuid,changed_night) is distinct from retained_parent then
                    raise exception 'The % overnight would change. Review the nights first.',changed_night using errcode='40001';
                end if;
            end loop;
        end if;
    end loop;
    return new;
end $$;
create trigger validate_handoff before insert or update of payload on tw_private.records for each row
when (new.kind='proposal' and new.payload->>'type'='handoff') execute function tw_private.validate_handoff();
create index handoff_occurrences on tw_private.records(family_id,(payload->>'occurrenceDate'))
where kind='proposal' and payload->>'type'='handoff' and payload->>'status'='approved';
create index pending_handoffs on tw_private.records(family_id)
where kind='proposal' and payload->>'type'='handoff' and payload->>'status'='pending';
revoke all on function tw_private.agreed_handoff(uuid,uuid,date,uuid), tw_private.validate_handoff(),
    tw_private.same_request_scope(jsonb,jsonb),tw_private.overnight_rule(uuid,uuid,date)
    from public, anon, authenticated;

-- Export the same shared caregiver labels that a parent sees in TheirWeek.
create or replace function public.google_claim(p_lease uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare l tw_private.google_links;
begin
 update tw_private.google_links set state='disconnecting',due_at=now(),remove_events=false where state='authorizing' and token is null and state_until < now()-interval '1 hour';
 update tw_private.google_links set lease=p_lease,lease_until=now()+interval '100 seconds' where id=(select id from tw_private.google_links where state in ('connected','disconnecting')
   and due_at<=now() and (lease_until is null or lease_until<now()) order by due_at for update skip locked limit 1) returning * into l;
 if not found then return null; end if;
 return to_jsonb(l)||jsonb_build_object('maps',(select coalesce(jsonb_agg(to_jsonb(m)-'link_id'),'[]') from tw_private.google_mappings m where link_id=l.id),
   'zone',(select time_zone from tw_private.families where id=l.family_id),
   'members',(
       select coalesce(jsonb_object_agg(m.user_id::text,
           case when lower(trim(m.display_name)) in ('mom','dad') then trim(m.display_name)
                when given.label is null or lower(given.label) in ('you','me') then 'Parent'
                else given.label end),'{}')
       from tw_private.members m
       cross join lateral (select
           case when nullif(trim(m.first_name),'') is not null and lower(trim(m.first_name)) not in ('you','me')
                then trim(m.first_name)
                else nullif((regexp_split_to_array(trim(m.display_name),'[[:space:]]+'))[1],'') end as label) given
       where m.family_id=l.family_id and m.ended_at is null and (m.role='parent' or exists (
           select 1 from tw_private.records r where r.family_id=l.family_id and r.kind='proposal'
             and r.payload->>'type'='handoff' and r.payload->>'status'='approved' and r.payload->>'replacement'=m.user_id::text
       ))
   ),
   'records',case when l.state='connected' then (select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'kind',r.kind,'payload',r.payload-'note')),'[]') from tw_private.records r where r.family_id=l.family_id and (r.kind in ('child','event') or (r.kind='proposal' and r.payload->>'status'='approved'))) else '[]'::jsonb end);
end $$;

-- Refresh existing cached family snapshots so previously accepted batches gain
-- their stored occurrence provenance on the next sync, including on upgrade.
insert into public.family_invalidations(recipient_id)
select distinct m.user_id from tw_private.members m
where m.ended_at is null and exists (
    select 1 from tw_private.custody_setup_items i join tw_private.records r on r.id=i.record_id
    where r.family_id=m.family_id and r.payload->>'status'='approved');

-- Released clients treat every unknown approved proposal as an overnight rule
-- and count approved records for their revision. Preserve that count with an
-- inert pickup receipt; only occurrence-aware clients can review a new handoff.
create function tw_private.legacy_handoff_records(rows jsonb) returns jsonb
language sql immutable set search_path='' as $$
    select coalesce(jsonb_agg(case when record->'payload'->>'type'='handoff' and record->>'kind'='proposal'
        then jsonb_set(record,'{payload}',((record->'payload') - 'pickupMinute') || '{"type":"pickup"}'::jsonb)
        else record end order by seq),'[]'::jsonb)
    from jsonb_array_elements(rows) with ordinality as entries(record,seq)
    where record->>'kind'<>'proposal' or record->'payload'->>'type' is distinct from 'handoff'
       or record->'payload'->>'status'='approved'
$$;
alter function public.sync_family_window(uuid,text) rename to sync_family_window_v2;
create function public.sync_family_window(p_family_id uuid,p_known_version text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb:=public.sync_family_window_v2(p_family_id,p_known_version);
begin
    if result ? 'records' then
        result:=jsonb_set(result,'{records}',tw_private.legacy_handoff_records(result->'records'));
    end if;
    return result;
end $$;
create or replace function public.list_records(p_family_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare m tw_private.members := tw_private.member(p_family_id);
begin
    return (select tw_private.legacy_handoff_records(coalesce(jsonb_agg(tw_private.record_json(r,m) order by r.created_at desc,r.id),'[]'))
        from tw_private.records r where r.family_id=p_family_id and tw_private.visible(r,m));
end $$;
revoke all on function tw_private.legacy_handoff_records(jsonb),public.sync_family_window(uuid,text)
    from public,anon,authenticated;
grant execute on function public.sync_family_window(uuid,text) to authenticated;
