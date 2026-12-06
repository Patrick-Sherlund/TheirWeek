-- Date keys stay in family-local civil time and all children share each leg.
create function tw_private.swap_leg(p jsonb, returning_nights boolean) returns jsonb
language sql immutable set search_path = '' as $$
    select case when returning_nights then coalesce((p->>'returnNights')::jsonb, jsonb_build_array(p->>'returnNight'))
                else coalesce((p->>'firstNights')::jsonb, jsonb_build_array(p->>'start')) end
$$;
revoke all on function tw_private.swap_leg(jsonb,boolean) from public, anon, authenticated;

create or replace function tw_private.approved_overnight(fid uuid, child uuid, night date) returns uuid
language sql stable set search_path = '' as $$
    select case payload->>'type'
        when 'cycle' then tw_private.cycle_overnight((payload->>'cycle')::jsonb, night)
        when 'swap' then (case when tw_private.swap_leg(payload,false) ? night::text then payload->>'replacement'
                              else payload->>'returnReplacement' end)::uuid
        else (payload->>'replacement')::uuid end
    from tw_private.records where family_id=fid and kind='proposal' and payload->>'status'='approved'
        and case payload->>'type'
            when 'swap' then (payload->>'childIDs')::jsonb ? child::text
                and (tw_private.swap_leg(payload,false) ? night::text or tw_private.swap_leg(payload,true) ? night::text)
            when 'exception' then payload->>'child'=child::text and night::text between payload->>'start' and payload->>'end'
            when 'cycle' then payload->>'child'=child::text and payload->>'start'<=night::text
            else false end
    order by (payload->>'baseRevision')::bigint desc limit 1
$$;

create or replace function tw_private.validate_swap() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
    p jsonb := new.payload;
    ids jsonb := (p->>'childIDs')::jsonb;
    taking jsonb; giving jsonb; leg record;
    first_parent uuid; return_parent uuid;
    item text; child uuid; child_name text;
begin
    -- Preserve the existing account-redaction and pending withdrawal/decline paths.
    if tg_op='UPDATE' and (old.payload->>'status'='approved' or p->>'status' in ('withdrawn','declined')) then return new; end if;
    first_parent := (p->>'replacement')::uuid;
    return_parent := (p->>'returnReplacement')::uuid;
    if first_parent is null or return_parent is null or first_parent=return_parent or
       (select count(*) from tw_private.members where family_id=new.family_id and role='parent'
           and ended_at is null and user_id in (first_parent,return_parent))<>2 then
        raise exception 'Choose two active parents for this swap';
    end if;
    if (p ? 'firstNights') <> (p ? 'returnNights') then raise exception 'Choose nights for both parents'; end if;
    taking := tw_private.swap_leg(p,false);
    giving := tw_private.swap_leg(p,true);
    if jsonb_typeof(taking) is distinct from 'array' or jsonb_typeof(giving) is distinct from 'array'
       or jsonb_array_length(taking)=0 or jsonb_array_length(giving)=0
       or taking->>0 is distinct from p->>'start' or giving->>0 is distinct from p->>'returnNight' then
        raise exception 'Choose nights for both parents';
    end if;
    if exists (select 1 from jsonb_array_elements(taking || giving) as t(value) group by value
               having count(*) > 1 or jsonb_typeof(value)<>'string') then
        raise exception 'Choose each night once';
    end if;
    if jsonb_typeof(ids) is distinct from 'array' or jsonb_array_length(ids)=0 or ids->>0 is distinct from p->>'child'
       or exists(select 1 from jsonb_array_elements_text(ids) as c(value) group by value having count(*)>1) then
        raise exception 'Choose children for this swap';
    end if;
    for item in select jsonb_array_elements_text(ids) loop
        perform tw_private.check_child(new.family_id,item);
        child := item::uuid;
        if item is distinct from child::text then raise exception 'Invalid child selection'; end if;
        for leg in
            select tw_private.day_key(value) as night, return_parent as expected from jsonb_array_elements_text(taking)
            union all
            select tw_private.day_key(value), first_parent from jsonb_array_elements_text(giving)
        loop
            if tw_private.approved_overnight(new.family_id,child,leg.night) is distinct from leg.expected then
                select coalesce(nullif(payload->>'firstName',''),payload->>'name','This child') into child_name
                    from tw_private.records where family_id=new.family_id and id=child and kind='child';
                raise exception '% has a different agreed overnight on %', child_name, leg.night using errcode='40001';
            end if;
        end loop;
    end loop;
    return new;
end $$;
