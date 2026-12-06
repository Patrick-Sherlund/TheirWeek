-- Run after migrations in a disposable database. No messages leave the database.
begin;
do $$
declare
    organizer uuid := gen_random_uuid(); recipient uuid := gen_random_uuid(); stranger uuid := gen_random_uuid();
    c1 uuid := gen_random_uuid(); c2 uuid := gen_random_uuid(); event uuid := gen_random_uuid(); f uuid;
    plan jsonb; later jsonb; plans jsonb; invite jsonb; delivery jsonb; receipt jsonb; claim jsonb;
    proposal tw_private.records; memberships jsonb; agreement jsonb; invalid jsonb;
    pending jsonb; review uuid; expected jsonb; cached_window jsonb; updated_window jsonb;
begin
    insert into auth.users(id,email,email_confirmed_at) values
        (organizer,'organizer@example.test',now()), (recipient,'co-parent@example.test',now()), (stranger,'elsewhere@example.test',now());
    insert into tw_private.pilot_organizers(user_id) values(organizer);
    perform set_config('request.jwt.claim.sub', organizer::text, true);
    perform public.resolve_parent_profile('Robin','Hill');
    f := public.ensure_onboarding_family(gen_random_uuid(),'America/Chicago');
    if not public.can_offer_setup_invitation(f) then raise exception 'Eligible setup was hidden'; end if;
    perform public.put_record(f,c1,'child','{"name":"Avery"}','{}',0,gen_random_uuid());
    perform public.put_record(f,c2,'child','{"name":"Jordan"}','{}',0,gen_random_uuid());
    perform public.put_record(f,event,'event',jsonb_build_object('date','2026-12-10','title','School play','child',c1),'{}',0,gen_random_uuid());
    plan := jsonb_build_object('setupMode','same','cycle',jsonb_build_object('pattern','Alternating weeks',
        'zoneID','America/Chicago','anchor','2026-11-30','parentA',organizer,'parentB','co-parent','startsWithA',true,
        'alternateChoiceA',true,'blocks','[]'::jsonb,'initialPickupMinute',540,'handlingParentID','co-parent'));
    plans := jsonb_build_object(c1,plan,c2,plan);
    for invalid in select value from jsonb_array_elements('[1400.25,1440,-1,"540",false,null]') loop
        begin
            perform public.save_organizer_calendar(f,jsonb_build_object(c1,jsonb_set(plan,'{cycle,initialPickupMinute}',invalid)),'{}',false);
            raise exception 'Invalid pickup minute was accepted' using errcode='XX000';
        exception when raise_exception then null; end;
    end loop;
    perform public.save_organizer_calendar(f,plans,'{}',false);
    perform public.save_organizer_calendar(f,plans,'{}',false);
    memberships := public.get_memberships()->0;
    if memberships->'organizer_plans' is distinct from plans or memberships->>'is_setup_organizer' is distinct from 'true'
        or memberships->>'calendar_organizer' is distinct from organizer::text or memberships->>'organizer_sage' is distinct from 'false'
        or exists(select 1 from tw_private.records where family_id=f and kind='proposal') then raise exception 'Solo save changed shared custody'; end if;
    invite := public.prepare_parent_invitation_email(f,gen_random_uuid(),'','','co-parent@example.test');
    if public.can_offer_setup_invitation(f) then raise exception 'Outstanding invitation still eligible'; end if;
    delivery := public.start_parent_invitation_delivery((invite->>'id')::uuid,organizer,'sink@example.test');
    perform public.finish_parent_invitation_delivery((invite->>'id')::uuid,(delivery->>'lease')::uuid,'fixture-delivery',false);
    receipt := public.parent_invitation_email_status(f);
    -- Later private edits on a different phone cannot change what the sender opted to share.
    later := jsonb_set(plan,'{cycle,initialPickupMinute}','630');
    begin
        perform public.save_organizer_calendar(f,jsonb_build_object(c1,later),'{}',true);
        raise exception 'Stale write succeeded' using errcode='XX000';
    exception when serialization_failure then null; end;
    perform public.save_organizer_calendar(f,jsonb_build_object(c1,later),plans,true);
    perform set_config('request.jwt.claim.sub',stranger::text,true);
    if public.get_memberships() <> '[]' or public.can_offer_setup_invitation(f) then raise exception 'Stranger acquired access'; end if;
    perform set_config('request.jwt.claim.sub', recipient::text, true);
    perform public.resolve_parent_profile('Sky','Lane');
    if public.preview_family_invitation(receipt->>'code')->>'family_id' is distinct from f::text or public.get_memberships() <> '[]'
        or exists(select 1 from tw_private.records where family_id=f and kind='proposal') then raise exception 'Preview disclosed or submitted private plans'; end if;
    claim := public.claim_invite(receipt->>'code','Sky','Lane');
    if claim->>'family_id' is distinct from f::text or public.claim_invite(receipt->>'code','Sky','Lane')->>'member_id' is distinct from claim->>'member_id'
        or public.can_offer_setup_invitation(f) then raise exception 'Acceptance changed family or eligibility'; end if;
    memberships := public.get_memberships()->0;
    if memberships ? 'organizer_plans' or memberships->>'calendar_organizer' is distinct from organizer::text or memberships->>'organizer_sage' is distinct from 'false'
        or memberships->>'first_name' is distinct from 'Sky' then raise exception 'Recipient saw the private backup or lost their caregiver identity'; end if;
    if (select count(*) from tw_private.records where family_id=f and kind='proposal' and payload->>'status'='pending') <> 2
        or (select count(*) from tw_private.records where family_id=f and id in (c1,c2,event)) <> 3 then raise exception 'Acceptance changed records or created duplicate proposals'; end if;
    for proposal in select * from tw_private.records where family_id=f and kind='proposal' loop
        agreement := (proposal.payload->>'cycle')::jsonb;
        if proposal.author is distinct from organizer or agreement->>'parentA' is distinct from organizer::text
           or agreement->>'parentB' is distinct from recipient::text or agreement->>'handlingParentID' is distinct from recipient::text
           or agreement->>'initialPickupMinute' is distinct from '540' or proposal.payload->>'child' not in (c1::text,c2::text)
           or (proposal.payload->>'calendarCaregiverIDs')::jsonb->>recipient::text is distinct from plan->'cycle'->>'parentB'
           or (proposal.payload->>'caregiverNames')::jsonb->>recipient::text is distinct from 'Sky Lane' then raise exception 'Accepted role or submitted schedule changed'; end if;
    end loop;
    pending := public.ensure_initial_rotation_reviews(f);
    review := (pending->0->>'initial_rotation_review_id')::uuid;
    select jsonb_object_agg(row->>'id',row->'revision') into expected from jsonb_array_elements(pending) row;
    if review is null or jsonb_array_length(pending)<>2 or pending->1->>'initial_rotation_review_id'<>review::text then
        raise exception 'The frozen shared schedule was split by a later private edit';
    end if;
    perform public.accept_initial_rotation_review(f,review,expected);
    perform public.accept_initial_rotation_review(f,review,expected);
    if (select count(*) from tw_private.outbox j join tw_private.custody_setup_items i on i.record_id=j.record_id
            where j.family_id=f and j.recipient=organizer and i.initial_review_id=review)<>1 then
        raise exception 'Expected one organizer notification for the accepted shared schedule'; end if;
    perform set_config('request.jwt.claim.sub', organizer::text, true);
    if public.can_offer_setup_invitation(f) or (public.get_memberships()->0->'organizer_plans')->c1::text is distinct from later
        or (select count(*) from tw_private.records where family_id=f and kind='proposal' and payload->>'status'='approved') <> 2 then raise exception 'Approval changed the private backup or caused the offer to recur'; end if;
    -- An upgraded phone may already cache the approved invitation records with no group metadata.
    delete from tw_private.initial_rotation_reviews where id=review;
    cached_window := public.sync_family_window_v4(f,'');
    if exists(select from jsonb_array_elements(cached_window->'records') r where r ? 'initial_rotation_review_id')
        then raise exception 'Pre-upgrade cache already contained review metadata'; end if;
    if public.ensure_initial_rotation_reviews(f)<>'[]' then raise exception 'Existing agreement reopened'; end if;
    updated_window := public.sync_family_window_v4(f,cached_window->>'version');
    if updated_window->'records' is null or
        (select count(*) from jsonb_array_elements(updated_window->'records') r where
            r->'payload'->>'status'='approved' and r ? 'initial_rotation_review_id')<>2 then
        raise exception 'Cached calendar did not receive the approved siblings’ review scope';
    end if;
    perform public.ensure_initial_rotation_reviews(f);
    if public.sync_family_window_v4(f,updated_window->>'version') ? 'records' then
        raise exception 'Reopening an unchanged agreement invalidated the calendar again'; end if;
    perform public.leave_family(f);
    if exists(select 1 from tw_private.organizer_calendar_plans where child_id in (c1,c2))
        or exists(select 1 from tw_private.invited_calendar_plans where invite_id=(invite->>'id')::uuid)
        or (select count(*) from tw_private.records where family_id=f and kind='proposal' and payload->>'status'='approved') <> 2 then raise exception 'Departure left private plans or deleted agreed nights'; end if;
end $$;
rollback;
