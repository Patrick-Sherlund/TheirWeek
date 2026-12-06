-- Recurring rules are recorded per child. Keep their exact occurrence references
-- for validation and updates, and compare effective transport terms across siblings.
-- A previous edit supplies current terms but does not create a new physical
-- transfer. Independent pickup and swap record IDs still delimit their scope.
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
