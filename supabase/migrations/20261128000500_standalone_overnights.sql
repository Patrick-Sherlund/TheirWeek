-- Store a one-way change as one proposal. Approval changes the effective plan
-- by making its reviewed child/night and transport terms visible together.
create function tw_private.overnight_transfers(p jsonb) returns jsonb
language sql immutable set search_path='' as $$
    select case when p->>'type'='overnight' then (p->>'handoffChanges')::jsonb else '[]'::jsonb end
$$;
create index standalone_overnights on tw_private.records(family_id,(payload->>'status'))
where kind='proposal' and payload->>'type'='overnight';

create or replace function tw_private.approved_overnight(fid uuid, child uuid, night date) returns uuid
language sql stable set search_path='' as $$
    select owner from (
        select (r.payload->>'baseRevision')::bigint as revision, tw_private.structural_overnight(fid,child,night) as owner
        from tw_private.overnight_rule(fid,child,night) r where r.id is not null
        union all
        select (r.payload->>'baseRevision')::bigint,(n->>'proposed')::uuid
        from tw_private.records r cross join lateral jsonb_array_elements((r.payload->>'overnightChanges')::jsonb) n
        where r.family_id=fid and r.kind='proposal' and r.payload->>'type' in ('handoff','overnight')
            and r.payload->>'status'='approved' and n->>'childID'=child::text and n->>'date'=night::text
    ) agreed order by revision desc limit 1
$$;

-- Occurrence references survive a move. An approved removal suppresses only
-- its own child's occurrence. Subsequent handoff amendments retain this identity.
alter function tw_private.agreed_handoff(uuid,uuid,date,uuid) rename to pre_standalone_handoff;
create function tw_private.agreed_handoff(fid uuid, child uuid, anchor_day date, ref uuid) returns jsonb
language plpgsql stable set search_path='' as $$
declare effect jsonb; h jsonb; subsequent jsonb; rev bigint; identity text; winning tw_private.records;
begin
    select e,(r.payload->>'baseRevision')::bigint into effect,rev
    from tw_private.records r cross join lateral jsonb_array_elements(tw_private.overnight_transfers(r.payload)) e
    where r.family_id=fid and r.kind='proposal' and r.payload->>'type'='overnight' and r.payload->>'status'='approved'
        and e->>'childID'=child::text and coalesce(e->'proposed',e->'current')->>'reference'=ref::text
        and coalesce(e->'proposed',e->'current')->>'anchor'=anchor_day::text
    order by (r.payload->>'baseRevision')::bigint desc,(e ? 'proposed') desc limit 1;
    if effect is null then return tw_private.pre_standalone_handoff(fid,child,anchor_day,ref); end if;
    h:=effect->'proposed';
    winning:=tw_private.overnight_rule(fid,child,anchor_day);
    if (winning.payload->>'baseRevision')::bigint>rev then
        return tw_private.pre_standalone_handoff(fid,child,anchor_day,ref);
    end if;
    if h is null then return null; end if;
    identity:=coalesce(tw_private.pre_standalone_handoff(fid,child,anchor_day,ref)->>'groupID','transition');
    select r.payload into subsequent from tw_private.records r
        where r.family_id=fid and r.kind='proposal' and r.payload->>'type'='handoff' and r.payload->>'status'='approved'
        and (r.payload->>'baseRevision')::bigint>rev and r.payload->>'occurrenceDate'=anchor_day::text
        and (r.payload->>'occurrenceRefs')::jsonb->>child::text=ref::text and r.payload->>'direction'=h->>'direction'
        and r.payload->>'destination'=h->>'destination' and r.payload->>'source' is not distinct from h->>'source'
    order by (r.payload->>'baseRevision')::bigint desc limit 1;
    return jsonb_strip_nulls(jsonb_build_object('groupID',identity,'source',h->>'source','destination',h->>'destination',
        'direction',h->>'direction','handoffZone',h->>'zone',
        'currentDate',coalesce(subsequent->>'start',h->>'date'),'currentActor',coalesce(subsequent->>'replacement',h->>'actor'),
        'currentMinute',case when subsequent is null then h->>'minute' else subsequent->>'pickupMinute' end,
        'currentLocation',nullif(case when subsequent is null then h->>'location' else subsequent->>'location' end,'')));
end $$;

alter function tw_private.day_handoffs(uuid,uuid,date) rename to pre_standalone_day_handoffs;
create function tw_private.day_handoffs(fid uuid, child uuid, d date)
returns table(anchor date,ref uuid,independent boolean,details jsonb)
language sql stable set search_path='' as $$
    select * from tw_private.pre_standalone_day_handoffs(fid,child,d)
    union
    select key.anchor,key.ref,false,h.details from (
        select distinct (e->'proposed'->>'anchor')::date as anchor,(e->'proposed'->>'reference')::uuid as ref
        from tw_private.records r cross join lateral jsonb_array_elements(tw_private.overnight_transfers(r.payload)) e
        where r.family_id=fid and r.kind='proposal' and r.payload->>'status'='approved' and r.payload->>'type'='overnight'
          and e->>'childID'=child::text and e->'proposed'->>'date'=d::text
    ) key cross join lateral (select tw_private.agreed_handoff(fid,child,key.anchor,key.ref) as details) h
    where h.details->>'currentDate'=d::text
$$;

create function tw_private.overnight_term(anchor date,ref uuid,details jsonb) returns jsonb
language sql immutable strict set search_path='' as $$
    select jsonb_strip_nulls(jsonb_build_object('anchor',anchor,'reference',ref,'date',details->>'currentDate',
        'direction',details->>'direction','source',details->>'source','destination',details->>'destination',
        'actor',details->>'currentActor','zone',details->>'handoffZone','location',coalesce(details->>'currentLocation',''),
        'minute',(details->>'currentMinute')::int))
$$;

-- Evaluate each consecutive run independently. A preserved transfer keeps its
-- negotiated driver, place, time and occurrence reference when its date moves.
create function tw_private.overnight_run_handoffs(fid uuid,child uuid,caregiver uuid,first_day date,last_day date)
returns setof jsonb language plpgsql stable set search_path='' as $$
declare
    d date; agreed_from uuid; agreed_to uuid; next_from uuid; next_to uuid; adult uuid;
    c jsonb; rotation uuid; minute integer; location text; h jsonb; candidate jsonb; i integer;
    removed jsonb:='[]'; added jsonb:='[]'; match_index integer;
begin
    for i in 0..last_day-first_day+1 loop
        d:=first_day+i;
        agreed_from:=tw_private.approved_overnight(fid,child,d-1);
        agreed_to:=tw_private.approved_overnight(fid,child,d);
        next_from:=case when d>first_day then caregiver else agreed_from end;
        next_to:=case when d<=last_day then caregiver else agreed_to end;
        if (agreed_from,agreed_to) is not distinct from (next_from,next_to) then continue; end if;
        if agreed_to is not null and agreed_from is distinct from agreed_to then
            for h in select tw_private.overnight_term(a.anchor,a.ref,a.details)
                from tw_private.day_handoffs(fid,child,d) a
                where not a.independent and a.details->>'source' is not distinct from agreed_from::text and a.details->>'destination'=agreed_to::text
                order by a.details->>'currentDate',(a.details->>'currentMinute')::int,a.ref loop
                removed:=removed||jsonb_build_array(h);
            end loop;
        end if;
        if next_to is not null and next_from is distinct from next_to then
            select (r.payload->>'cycle')::jsonb,r.id into c,rotation from tw_private.records r
            where r.family_id=fid and r.kind='proposal' and r.payload->>'status'='approved' and r.payload->>'type'='cycle'
              and r.payload->>'child'=child::text and r.payload->>'start'<=d::text
            order by (r.payload->>'baseRevision')::bigint desc,r.id limit 1;
            if next_from is null then
                if c->>'anchor' is distinct from d::text or c->>'initialPickupMinute' is null then continue; end if;
                minute:=(c->>'initialPickupMinute')::int;
                location:=c->>'initialPickupLocation';
            else
                if c->>'handoffMinute' is null and c->>'handlingParentID' is null then continue; end if;
                minute:=(c->>'handoffMinute')::int;
                location:=c->>'handoffLocation';
            end if;
            adult:=coalesce((c->>'handlingParentID')::uuid,next_to);
            added:=added||jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('anchor',d,'reference',rotation,
                'date',d,'direction',case when adult=next_from then 'dropoff' else 'pickup' end,'source',next_from,
                'destination',next_to,'actor',adult,'zone',c->>'zoneID','location',coalesce(nullif(btrim(location),''),''),
                'minute',minute)));
        end if;
    end loop;
    for h in select jsonb_array_elements(removed) loop
        select (ord-1)::integer,a into match_index,candidate from jsonb_array_elements(added) with ordinality x(a,ord)
            where a->>'source' is not distinct from h->>'source' and a->>'destination'=h->>'destination' order by ord limit 1;
        if found then
            added:=added-match_index;
            candidate:=h||jsonb_build_object('date',candidate->>'date');
            if candidate=h then continue; end if;
        else
            -- At a cycle's first pickup the same occurrence can remain on its
            -- original date with a different destination and handling adult.
            select (ord-1)::integer,a into match_index,candidate from jsonb_array_elements(added) with ordinality x(a,ord)
                where a->>'anchor'=h->>'anchor' and a->>'reference'=h->>'reference' and a->>'date'=h->>'date'
                order by ord limit 1;
            if found then added:=added-match_index; end if;
        end if;
        return next jsonb_strip_nulls(jsonb_build_object('childID',child,'current',h,'proposed',candidate));
    end loop;
    for candidate in select jsonb_array_elements(added) loop
        return next jsonb_build_object('childID',child,'proposed',candidate);
    end loop;
    return;
end $$;

create function tw_private.validate_standalone_overnight() returns trigger
language plpgsql security definer set search_path='' as $$
declare
    p jsonb:=new.payload; ids jsonb:=(p->>'childIDs')::jsonb; nights jsonb:=(p->>'nights')::jsonb;
    submitted_nights jsonb:=(p->>'overnightChanges')::jsonb; submitted_handoffs jsonb:=tw_private.overnight_transfers(p);
    caregiver uuid:=(p->>'replacement')::uuid; caregiver_name text; owner uuid; child_key text; name text; d date; run record; term jsonb;
    expected_nights jsonb:='[]'; expected_handoffs jsonb:='[]'; live_revision bigint;
begin
    if tg_op='UPDATE' and (old.payload->>'status'='approved' or p->>'status' in ('withdrawn','declined')) then return new; end if;
    select coalesce(nullif(btrim(first_name),''),nullif(btrim(display_name),''),'the proposed parent') into caregiver_name
        from tw_private.members where family_id=new.family_id and role='parent' and ended_at is null and user_id=caregiver;
    if not found or caregiver::text is distinct from p->>'replacement' then raise exception 'Choose an active co-parent.'; end if;
    if jsonb_typeof(ids) is distinct from 'array' or jsonb_array_length(ids)=0 or ids->>0 is distinct from p->>'child'
       or exists(select 1 from jsonb_array_elements(ids) x group by x having count(*)>1 or jsonb_typeof(x)<>'string') then
        raise exception 'Choose the children for this overnight change.'; end if;
    if jsonb_typeof(nights) is distinct from 'array' or jsonb_array_length(nights)=0
       or nights is distinct from (select jsonb_agg(key order by key) from (select distinct tw_private.day_key(x) as key from jsonb_array_elements_text(nights) x) keys)
       or nights->>0 is distinct from p->>'start' or p ?| array['returnNights','returnNight','returnReplacement']
       then raise exception 'Choose distinct overnight dates in calendar order.'; end if;
    if jsonb_typeof(submitted_nights) is distinct from 'array' or jsonb_typeof(submitted_handoffs) is distinct from 'array'
        then raise exception 'Review the nights and resulting handoffs.'; end if;
    for child_key in select jsonb_array_elements_text(ids) loop
        perform tw_private.check_child(new.family_id,child_key);
        if child_key::uuid::text<>child_key then raise exception 'Invalid child selection'; end if;
        select coalesce(nullif(payload->>'firstName',''),payload->>'name') into name from tw_private.records r where r.id=child_key::uuid and kind='child';
        for d in select tw_private.day_key(x) from jsonb_array_elements_text(nights) x loop
            owner:=tw_private.approved_overnight(new.family_id,child_key::uuid,d);
            if owner is null then
                raise exception 'No overnight is scheduled for % on %. Review this night.',name,d using errcode='40001';
            elsif owner=caregiver then
                raise exception '% already stays with % on %. Review this overnight.',name,caregiver_name,d using errcode='40001';
            elsif not exists(select 1 from tw_private.members m where m.family_id=new.family_id and m.user_id=owner and role='parent' and ended_at is null) then
                raise exception 'The agreed caregiver for % on % needs review.',name,d using errcode='40001';
            end if;
            term:=jsonb_build_object('childID',child_key,'date',d,'current',owner,'proposed',caregiver);
            if not submitted_nights @> jsonb_build_array(term) then
                raise exception 'The overnight for % on % changed. Review this night.',name,d using errcode='40001';
            end if;
            expected_nights:=expected_nights||jsonb_build_array(term);
        end loop;
        for run in select min(key) as first_day,max(key) as last_day from (
            select x::date as key,x::date-row_number() over(order by x)::integer as group_key from jsonb_array_elements_text(nights) x
        ) k group by group_key order by min(key) loop
            for term in select * from tw_private.overnight_run_handoffs(new.family_id,child_key::uuid,caregiver,run.first_day,run.last_day) loop
                if exists(select 1 from tw_private.day_handoffs(new.family_id,child_key::uuid,(term->'proposed'->>'date')::date) transfer
                    where transfer.independent and (transfer.details->>'currentMinute')::int=(term->'proposed'->>'minute')::int
                    and transfer.details->>'currentActor'<>term->'proposed'->>'actor') then
                    raise exception 'The agreed pickup for % on % has a different adult at that time.',name,term->'proposed'->>'date'
                        using errcode='40001';
                end if;
                if not submitted_handoffs @> jsonb_build_array(term) then
                    raise exception 'The handoff for % on % changed. Review this handoff.',name,coalesce(term->'current',term->'proposed')->>'date'
                        using errcode='40001';
                end if;
                expected_handoffs:=expected_handoffs||jsonb_build_array(term);
            end loop;
        end loop;
    end loop;
    if jsonb_array_length(submitted_nights)<>jsonb_array_length(expected_nights) or not expected_nights @> submitted_nights
       or jsonb_array_length(submitted_handoffs)<>jsonb_array_length(expected_handoffs) or not expected_handoffs @> submitted_handoffs then
        select x into term from jsonb_array_elements(submitted_handoffs) x where not expected_handoffs @> jsonb_build_array(x) limit 1;
        if term is not null then
            select coalesce(nullif(r.payload->>'firstName',''),r.payload->>'name') into name from tw_private.records r
                where r.family_id=new.family_id and r.kind='child' and r.id::text=term->>'childID';
            raise exception 'The handoff for % on % changed. Review this handoff.',coalesce(name,'the selected children'),
                coalesce(term->'current',term->'proposed')->>'date' using errcode='40001';
        end if;
        raise exception 'Review the changed overnight dates and handoffs.' using errcode='40001';
    end if;
    -- Serialize accepted overlays in approval order even when an unrelated
    -- family edit happened after submission. The immutable reviewed terms survive.
    select schedule_revision into live_revision from tw_private.families where tw_private.families.id=new.family_id;
    new.payload:=jsonb_set(p,'{baseRevision}',to_jsonb((live_revision-case when p->>'status'='approved' then 1 else 0 end)::text));
    return new;
end $$;

create trigger validate_standalone_overnight before insert or update of payload on tw_private.records for each row
when (new.kind='proposal' and new.payload->>'type'='overnight') execute function tw_private.validate_standalone_overnight();

create function tw_private.standalone_dates(p jsonb, child text) returns datemultirange
language sql immutable set search_path='' as $$
    select coalesce(range_agg(daterange(day,day,'[]')),'{}'::datemultirange) from (
        select tw_private.day_key(x) as day from jsonb_array_elements_text((p->>'nights')::jsonb) x
        union select tw_private.day_key(t->>'date') from jsonb_array_elements(tw_private.overnight_transfers(p)) e
        cross join lateral (values(e->'current'),(e->'proposed')) x(t)
        where t is not null and (child is null or e->>'childID'=child)
    ) dates
$$;
alter function tw_private.request_dates(jsonb) rename to pre_standalone_request_dates;
create function tw_private.request_dates(p jsonb) returns datemultirange language sql immutable set search_path='' as $$
    select case when p->>'type'='overnight' then tw_private.standalone_dates(p,null) else tw_private.pre_standalone_request_dates(p) end
$$;

alter function tw_private.reservation_dates(jsonb,jsonb) rename to pre_standalone_reservations;
create function tw_private.reservation_dates(a jsonb,b jsonb) returns datemultirange
language plpgsql immutable set search_path='' as $$
declare
    proposal jsonb; other jsonb; child text; nights datemultirange; dates datemultirange; result datemultirange:='{}';
begin
    if a->>'type'<>'overnight' and b->>'type'<>'overnight' then
        return tw_private.pre_standalone_reservations(a,b);
    end if;
    if a->>'type'='overnight' then proposal:=a; other:=b; else proposal:=b; other:=a; end if;
    for child in select x from jsonb_array_elements_text((proposal->>'childIDs')::jsonb) x
        where coalesce((other->>'childIDs')::jsonb,jsonb_build_array(other->>'child')) ? x loop
        if other->>'type'='handoff' then
            select range_agg(daterange(x::date,x::date,'[]')) into nights from jsonb_array_elements_text((proposal->>'nights')::jsonb) x;
            result:=result+(nights*tw_private.handoff_night_dates(other,child));
            if exists(select 1 from jsonb_array_elements(tw_private.overnight_transfers(proposal)) e
                cross join lateral (values(e->'current'),(e->'proposed')) x(t) where e->>'childID'=child and
                t->>'reference'=(other->>'occurrenceRefs')::jsonb->>child and t->>'anchor'=other->>'occurrenceDate') then
                result:=result+datemultirange(daterange((other->>'currentDate')::date,(other->>'currentDate')::date,'[]'));
            end if;
        else
            dates:=case when other->>'type'='overnight' then tw_private.standalone_dates(other,child)
                        else tw_private.request_dates(other) end;
            result:=result+(tw_private.standalone_dates(proposal,child)*dates);
        end if;
    end loop;
    return result;
end $$;

create or replace function tw_private.preserve_swap_children() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    if exists(select 1 from tw_private.families where id=old.family_id) and exists (
        select 1 from tw_private.records where family_id=old.family_id and kind='proposal'
        and payload->>'type' in ('swap','pickup','handoff','overnight') and (payload->>'childIDs')::jsonb ? old.id::text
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
        and payload->>'type' in ('swap','exception','pickup','handoff','overnight') and payload->>'status' = 'pending';
    return new;
end $$;

drop trigger validate_fields on tw_private.records;
create trigger validate_fields before insert or update on tw_private.records for each row
when (new.kind <> 'proposal' or (coalesce(new.payload->>'type','') not in ('swap','pickup','handoff','overnight')
    and not (new.payload->>'type' = 'exception' and new.payload->>'status' in ('declined','withdrawn'))))
execute function tw_private.validate_record();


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
                if old.payload->>'type' is distinct from 'cycle' or data->>'type' is distinct from 'cycle'
                   or data->>'child' is distinct from old.payload->>'child' then
                    raise exception 'Only the current child rotation can be amended' using errcode = '42501';
                end if;
                if data->>'baseRevision' is distinct from old.payload->>'baseRevision'
                   or data->>'baseRevision' is distinct from f.schedule_revision::text then
                    raise exception 'Calendar has changed' using errcode = '40001';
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


-- Earlier clients cannot review these decisions or render their accepted
-- boundaries. Keep their existing compatibility behavior for legacy requests.
alter function public.sync_family_window_v3(uuid,text) rename to sync_family_window_v4;
create function tw_private.before_standalone_review(rows jsonb) returns jsonb
language plpgsql immutable set search_path='' as $$
begin
    if exists(select 1 from jsonb_array_elements(rows) r where r->>'kind'='proposal' and r->'payload'->>'type'='overnight'
        and r->'payload'->>'status'='approved') then
        raise exception 'Update TheirWeek to see the agreed overnight changes.' using errcode='PT426';
    end if;
    return (select coalesce(jsonb_agg(r order by seq),'[]') from jsonb_array_elements(rows) with ordinality t(r,seq)
        where not (r->>'kind'='proposal' and r->'payload'->>'type'='overnight'));
end $$;
create function public.sync_family_window_v3(p_family_id uuid,p_known_version text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb:=public.sync_family_window_v4(p_family_id,p_known_version);
begin
    if result ? 'records' then result:=jsonb_set(result,'{records}',tw_private.before_standalone_review(result->'records')); end if;
    return result;
end $$;
create or replace function tw_private.legacy_handoff_records(rows jsonb) returns jsonb language sql immutable set search_path='' as $$
    select tw_private.pre_occurrence_records(tw_private.before_combined_review(tw_private.before_standalone_review(rows)))
$$;
revoke all on function tw_private.overnight_transfers(jsonb),tw_private.approved_overnight(uuid,uuid,date),
    tw_private.agreed_handoff(uuid,uuid,date,uuid),tw_private.day_handoffs(uuid,uuid,date),tw_private.overnight_term(date,uuid,jsonb),
    tw_private.overnight_run_handoffs(uuid,uuid,uuid,date,date),tw_private.validate_standalone_overnight(),tw_private.standalone_dates(jsonb,text),
    tw_private.request_dates(jsonb),tw_private.reservation_dates(jsonb,jsonb),tw_private.before_standalone_review(jsonb),
    public.sync_family_window_v3(uuid,text) from public,anon,authenticated;
grant execute on function public.sync_family_window_v3(uuid,text) to authenticated;
