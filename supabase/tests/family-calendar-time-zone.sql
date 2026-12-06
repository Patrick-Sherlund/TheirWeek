begin;
do $$
declare
    organizer uuid := gen_random_uuid();
    coparent uuid := gen_random_uuid();
    viewer uuid := gen_random_uuid();
    outsider uuid := gen_random_uuid();
    family uuid; code text; request uuid;
    child uuid := gen_random_uuid();
    proposal uuid := gen_random_uuid();
    cycle jsonb; terms jsonb; notices bigint;
begin
    insert into auth.users(id) values (organizer), (coparent), (viewer), (outsider);
    insert into tw_private.pilot_organizers(user_id) values (organizer);
    perform set_config('request.jwt.claim.sub', organizer::text, true);
    family := public.create_family('Existing household', 'America/Chicago', 'Alice');
    code := public.issue_invite(family, 'parent');
    perform set_config('TimeZone', 'Asia/Tokyo', true);
    perform set_config('request.jwt.claim.sub', coparent::text, true);
    request := (public.claim_invite(code, 'Ben')->>'id')::uuid;
    if exists(select 1 from tw_private.members where family_id=family and user_id=coparent) then
        raise exception 'Joining by code accepted without approval';
    end if;
    perform set_config('request.jwt.claim.sub', organizer::text, true);
    perform public.decide_invite(request, true);
    insert into tw_private.members(family_id,user_id,role,display_name) values(family,viewer,'viewer','Casey');
    perform set_config('request.jwt.claim.sub', coparent::text, true);
    if public.get_memberships()->0->>'time_zone' is distinct from 'America/Chicago' then
        raise exception 'Joining from Tokyo did not inherit the original zone';
    end if;
    perform set_config('request.jwt.claim.sub', organizer::text, true);
    perform public.put_record(family,child,'child','{"name":"Sam"}','{}',0,gen_random_uuid());
    cycle := jsonb_build_object('pattern','Alternating weeks','anchor','2026-10-26','zoneID','America/Chicago',
                                'parentA',organizer,'parentB',coparent,'startsWithA',true,'alternateChoiceA',true,
                                'handoffMinute',540,'blocks','[]'::jsonb);
    terms := jsonb_build_object('type','cycle','status','pending','proposer',organizer,'baseRevision','0',
                                'start','2026-10-26','child',child,'cycle',cycle::text,'title','Alternating weeks');
    perform public.submit_custody_setup(family,gen_random_uuid(),array[child],
                                        jsonb_build_array(jsonb_build_object('id',proposal,'payload',terms)));
    select count(*) into notices from public.family_invalidations;
    perform set_config('request.jwt.claim.sub', coparent::text, true);
    perform public.set_family_time_zone(family, 'America/New_York', 'America/Chicago');
    perform public.set_family_time_zone(family, 'America/New_York', 'America/Chicago');
    if (select count(*) from public.family_invalidations) <> notices + 3 then
        raise exception 'Zone update notifications were lost or duplicated on retry';
    end if;
    if public.get_memberships()->0->>'time_zone' is distinct from 'America/New_York'
       or (select name from tw_private.families where id=family) is distinct from 'Existing household' then
        raise exception 'Explicit change rewrote the name or failed to update zone';
    end if;
    perform public.put_record(family,proposal,'proposal',terms || '{"status":"approved"}','{}',1,gen_random_uuid());
    if (select (payload->>'cycle')::jsonb->>'zoneID' from tw_private.records where id=proposal) <> 'America/Chicago' then
        raise exception 'Approval changed the terms submitted before the time-zone edit';
    end if;
    begin
        perform public.set_family_time_zone(family, 'Europe/Paris', 'America/Chicago');
        raise exception 'Overwrote a newer edit';
    exception when serialization_failure then null; end;
    begin
        perform public.set_family_time_zone(family, 'Invented/Place', 'America/New_York');
        raise exception 'Invalid zone saved';
    exception when invalid_parameter_value then null; end;
    perform set_config('request.jwt.claim.sub', viewer::text, true);
    begin
        perform public.set_family_time_zone(family, 'Europe/Paris', 'America/New_York');
        raise exception 'Viewer changed the family calendar';
    exception when insufficient_privilege then null; end;
    perform set_config('request.jwt.claim.sub', outsider::text, true);
    begin
        perform public.set_family_time_zone(family, 'Europe/Paris', 'America/New_York');
        raise exception 'Unrelated account changed the family calendar';
    exception when insufficient_privilege then null; end;
    if (select time_zone from tw_private.families where id=family) <> 'America/New_York' then
        raise exception 'Failed change rewrote the calendar';
    end if;
end $$;
rollback;
