-- One versioned proposal swaps two overnight assignments across every selected child.
create or replace function tw_private.check_proposal(f tw_private.families,m tw_private.members,old tw_private.records,data jsonb) returns void language plpgsql set search_path = '' as $$
declare status text := data->>'status'; actor_key text := lower(m.user_id::text); previous text := lower(old.payload->>'proposer');
begin
    if m.role<>'parent' or (select count(*) from tw_private.members where family_id=f.id and role='parent' and ended_at is null)<>2 then raise exception 'Two active parents required'; end if;
    if status is null or data->>'type' is null or (data->>'type') not in ('cycle','exception','swap') then raise exception 'Invalid custody proposal'; end if;
    if old.id is null then
        if status<>'pending' or lower(data->>'proposer') is distinct from actor_key or (data->>'baseRevision') is distinct from f.schedule_revision::text then raise exception 'Invalid new proposal or stale calendar'; end if;
    else
        if old.payload->>'status'<>'pending' then raise exception 'Custody decision is final'; end if;
        if status in ('approved','declined','withdrawn') then
            if (data-'status')<>(old.payload-'status') then raise exception 'Decision cannot alter proposal'; end if;
            if (status='withdrawn')<>(previous=actor_key) then raise exception 'Invalid decision actor' using errcode='42501'; end if;
        elsif status='pending' then
            if lower(data->>'proposer') is distinct from actor_key then raise exception 'Invalid proposer' using errcode='42501'; end if;
            if previous=actor_key then
                if old.payload->>'type' is distinct from 'cycle' or data->>'type' is distinct from 'cycle'
                   or data->>'child' is distinct from old.payload->>'child' then
                    raise exception 'Only the current child rotation can be amended' using errcode='42501';
                end if;
                if data->>'baseRevision' is distinct from old.payload->>'baseRevision'
                   or data->>'baseRevision' is distinct from f.schedule_revision::text then
                    raise exception 'Calendar has changed' using errcode='40001';
                end if;
            end if;
        else raise exception 'Invalid decision'; end if;
        if status in ('approved','pending') and (data->>'baseRevision') is distinct from f.schedule_revision::text then raise exception 'Calendar has changed'; end if;
        if status='approved' then update tw_private.families set schedule_revision=schedule_revision+1 where id=f.id; end if;
    end if;
end $$;

-- Match CustodyCycle.holder and the calendar exporter using family-local date arithmetic.
create function tw_private.cycle_overnight(c jsonb, night date) returns uuid
language plpgsql immutable set search_path = '' as $$
declare
    anchor date := (c->>'anchor')::date; delta integer := night-anchor;
    weekday integer := extract(isodow from anchor)::integer - 1;
    first_a boolean := (c->>'startsWithA')::boolean; alternate_a boolean := (c->>'alternateChoiceA')::boolean;
    phase integer; slot integer; total integer; first_weekend boolean; owner_a boolean; block jsonb;
begin
    if delta < 0 then return null; end if;
    case c->>'pattern'
    when 'Alternating weeks' then owner_a := ((delta/7)%2=0) = first_a;
    when '2–2–3' then
        phase := case when c->>'startsAtFirstBlock'='true' then 0 else weekday end;
        slot := (phase+delta)%14;
        owner_a := (((slot%7 < 2 or slot%7 >= 4) = (slot < 7)) = (phase < 2 or phase >= 4)) = first_a;
    when '2–2–5–5' then
        slot := (weekday+delta)%14;
        owner_a := case when weekday<2 then first_a when weekday<4 then not first_a else alternate_a end;
        first_weekend := case when weekday>=4 then first_a else alternate_a end;
        owner_a := case when slot%7<2 then owner_a when slot%7<4 then not owner_a else (slot<7)=first_weekend end;
    when 'Custom' then
        select sum((value->>'days')::integer) into total from jsonb_array_elements(c->'blocks');
        if coalesce(total,0)<=0 then return null; end if;
        slot := delta%total;
        for block in select value from jsonb_array_elements(c->'blocks') loop
            if slot < (block->>'days')::integer then owner_a := (block->>'firstParent')::boolean; exit; end if;
            slot := slot-(block->>'days')::integer;
        end loop;
    else return null;
    end case;
    return case when owner_a then (c->>'parentA')::uuid else (c->>'parentB')::uuid end;
end $$;

create function tw_private.approved_overnight(fid uuid, child uuid, night date) returns uuid
language sql stable set search_path = '' as $$
    select case payload->>'type'
        when 'cycle' then tw_private.cycle_overnight((payload->>'cycle')::jsonb,night)
        when 'swap' then (case when payload->>'start'=night::text then payload->>'replacement' else payload->>'returnReplacement' end)::uuid
        else (payload->>'replacement')::uuid end
    from tw_private.records where family_id=fid and kind='proposal' and payload->>'status'='approved'
        and case payload->>'type'
            when 'swap' then (payload->>'childIDs')::jsonb ? child::text and night::text in (payload->>'start',payload->>'returnNight')
            when 'exception' then payload->>'child'=child::text and night::text between payload->>'start' and payload->>'end'
            when 'cycle' then payload->>'child'=child::text and payload->>'start'<=night::text
            else false end
        order by (payload->>'baseRevision')::bigint desc limit 1
$$;

create function tw_private.validate_swap() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
    p jsonb := new.payload; ids jsonb := (p->>'childIDs')::jsonb;
    first_night date; return_night date; first_parent uuid; return_parent uuid;
    item text; child uuid; seen uuid[] := '{}';
begin
    -- Account deletion can redact parent identities in previously agreed history.
    if tg_op='UPDATE' and old.payload->>'status'='approved' then return new; end if;
    -- The command already checked the immutable payload when resolving a proposed swap.
    if tg_op='UPDATE' and p->>'status' in ('withdrawn','declined') then return new; end if;
    first_night := tw_private.day_key(p->>'start');
    return_night := tw_private.day_key(p->>'returnNight');
    first_parent := (p->>'replacement')::uuid;
    return_parent := (p->>'returnReplacement')::uuid;
    if first_night=return_night or first_parent is null or return_parent is null or first_parent=return_parent
       or (select count(*) from tw_private.members where family_id=new.family_id and role='parent'
           and ended_at is null and user_id in (first_parent,return_parent))<>2 then
        raise exception 'Choose one night with each active parent';
    end if;
    if jsonb_typeof(ids) is distinct from 'array' or jsonb_array_length(ids)=0
       or ids->>0 is distinct from p->>'child' then raise exception 'Choose children for this swap'; end if;
    for item in select jsonb_array_elements_text(ids) loop
        perform tw_private.check_child(new.family_id,item);
        child := item::uuid;
        if item <> child::text or child=any(seen) then raise exception 'Invalid child selection'; end if;
        seen := array_append(seen,child);
        if tw_private.approved_overnight(new.family_id,child,first_night) is distinct from return_parent or
           tw_private.approved_overnight(new.family_id,child,return_night) is distinct from first_parent then
            raise exception 'The selected nights no longer match every child’s agreed schedule' using errcode='40001';
        end if;
    end loop;
    return new;
end $$;

drop trigger validate_fields on tw_private.records;
create trigger validate_fields before insert or update on tw_private.records for each row
    when (new.kind<>'proposal' or new.payload->>'type' is distinct from 'swap') execute function tw_private.validate_record();
create trigger validate_swap before insert or update on tw_private.records for each row
    when (new.kind='proposal' and new.payload->>'type'='swap') execute function tw_private.validate_swap();

create function tw_private.preserve_swap_children() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    if exists(select 1 from tw_private.families where id=old.family_id) and exists (
        select 1 from tw_private.records where family_id=old.family_id and kind='proposal' and payload->>'type'='swap'
        and (payload->>'childIDs')::jsonb ? old.id::text) then raise exception 'This child has family history'; end if;
    return old;
end $$;
create trigger preserve_swap_children before delete on tw_private.records for each row
    when (old.kind='child') execute function tw_private.preserve_swap_children();

-- A pending swap cannot be decided after either parent leaves. Accepted history is retained.
create function tw_private.close_departed_swaps() returns trigger language plpgsql security definer set search_path='' as $$
begin
    update tw_private.records set payload=jsonb_set(payload,'{status}','"withdrawn"'),revision=revision+1
      where family_id=new.family_id and kind='proposal' and payload->>'type'='swap' and payload->>'status'='pending';
    return new;
end $$;
create trigger close_departed_swaps after update of ended_at on tw_private.members for each row
    when (old.ended_at is null and new.ended_at is not null and new.role='parent') execute function tw_private.close_departed_swaps();
revoke all on function tw_private.cycle_overnight(jsonb,date),tw_private.approved_overnight(uuid,uuid,date),
    tw_private.validate_swap(),tw_private.preserve_swap_children(),tw_private.close_departed_swaps() from public,anon,authenticated;
