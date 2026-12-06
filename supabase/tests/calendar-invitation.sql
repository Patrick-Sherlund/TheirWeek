-- Email-only setup invitation with an authorized organizer and two signed-in identities.
begin;
do $$
declare organizer uuid := gen_random_uuid(); recipient uuid := gen_random_uuid(); stranger uuid := gen_random_uuid();
    family uuid; child uuid := gen_random_uuid(); operation uuid := gen_random_uuid(); retry uuid := gen_random_uuid();
    invite jsonb; other jsonb; dispatch jsonb; accepted jsonb; open_code jsonb;
begin
    if has_function_privilege('anon','public.can_offer_setup_invitation(uuid)','execute')
       or has_function_privilege('anon','public.parent_invitation_delivery_status(uuid)','execute')
    then raise exception 'Public invitation metadata'; end if;
    insert into auth.users(id,email,email_confirmed_at) values(organizer,'organizer@setup.test',now()),
        (recipient,'invited@setup.test',now()),(stranger,'other@setup.test',now());
    insert into tw_private.pilot_organizers(user_id) values(organizer);
    perform set_config('request.jwt.claim.sub',organizer::text,true);
    perform public.resolve_parent_profile('Morgan','Lee');
    family := public.ensure_onboarding_family(gen_random_uuid(),'America/Chicago');
    perform public.put_record(family,child,'child','{"name":"Quinn"}','{}',0,gen_random_uuid());
    if not public.can_offer_setup_invitation(family) then raise exception 'New organizer cannot see sheet'; end if;
    open_code := public.prepare_parent_invitation(family,gen_random_uuid());
    if public.can_offer_setup_invitation(family) then raise exception 'Open invitation improperly allowed offer'; end if;
    begin
        perform public.prepare_parent_invitation_email(family,gen_random_uuid(),'','','invited@setup.test');
        raise exception 'Email-only send duplicated an open code' using errcode='XX000';
    exception when raise_exception then
        if sqlerrm <> 'A co-parent invitation is already open. Review it in Family settings.' then raise; end if;
    end;
    perform public.decide_invite((open_code->>'id')::uuid,false);
    -- Missing mail configuration can leave a prepared but never dispatched code.
    -- Reopening Settings recovers it; a corrected address can replace it safely.
    other := public.prepare_parent_invitation_email(family,gen_random_uuid(),'','','mistyped@setup.test');
    if public.parent_invitation_delivery_status(family)->>'id' <> other->>'id' then
        raise exception 'Undelivered invitation disappeared on reopen';
    end if;
    invite := public.prepare_parent_invitation_email(family,operation,'','','invited@setup.test');
    if (select status from tw_private.invites where id=(other->>'id')::uuid) <> 'cancelled' then
        raise exception 'Undelivered earlier destination remained active';
    end if;
    if invite->>'first_name' <> '' or invite->>'last_name' <> '' or invite->>'status' <> 'unsent'
       or not (select share_setup_calendar from tw_private.parent_invitation_emails where invite_id=(invite->>'id')::uuid)
       or public.can_offer_setup_invitation(family)
       or public.parent_invitation_delivery_status(family)->>'request_id' <> operation::text
    then raise exception 'Unsent invitation created wrong state'; end if;
    dispatch := public.start_parent_invitation_delivery((invite->>'id')::uuid,organizer,'mail@setup.test');
    perform public.finish_parent_invitation_delivery((invite->>'id')::uuid,(dispatch->>'lease')::uuid,null,false);
    begin
        perform public.prepare_parent_invitation_email(family,gen_random_uuid(),'','','different@setup.test');
        raise exception 'Uncertain delivery replaced by another email' using errcode='XX000';
    exception when raise_exception then
        if sqlerrm <> 'A co-parent invitation is already open. Review it in Family settings.' then raise; end if;
    end;
    -- A different phone must not start a new provider operation when it
    -- retries an ambiguous send after the provider's idempotency window.
    update tw_private.invites set expires_at = now()-interval '1 minute' where id=(invite->>'id')::uuid;
    if public.parent_invitation_delivery_status(family)->>'request_id' <> operation::text then raise exception 'Expired uncertainty lost its original operation'; end if;
    begin
        perform public.prepare_parent_invitation_email(family,gen_random_uuid(),'','','invited@setup.test');
        raise exception 'Unconfirmed expired delivery issued a second email' using errcode='XX000';
    exception when raise_exception then
        if sqlerrm <> 'The delivery window has closed. Check the invitation before sending again.' then raise; end if;
    end;
    update tw_private.invites set expires_at = (invite->>'expires_at')::timestamptz where id=(invite->>'id')::uuid;
    other := public.prepare_parent_invitation_email(family,retry,'','','Invited@Setup.Test');
    if other <> invite or (select count(*) from tw_private.invites where family_id=family and role='parent' and status='open') <> 1
       then raise exception 'Retry duplicated invitation'; end if;
    dispatch := public.start_parent_invitation_delivery((invite->>'id')::uuid,organizer,'mail@setup.test');
    perform public.finish_parent_invitation_delivery((invite->>'id')::uuid,(dispatch->>'lease')::uuid,'sink-message',false);
    if public.parent_invitation_delivery_status(family)->>'status' <> 'sent' then raise exception 'Sent not visible'; end if;
    perform set_config('request.jwt.claim.sub',stranger::text,true);
    if public.can_offer_setup_invitation(family) or public.preview_family_invitation(invite->>'code') is not null then raise exception 'Wrong account could access invitation'; end if;
    perform set_config('request.jwt.claim.sub',recipient::text,true);
    if public.get_memberships() <> '[]'::jsonb or public.preview_family_invitation(invite->>'code')->>'family_id' <> family::text
       or public.get_memberships() <> '[]'::jsonb then raise exception 'Premature membership'; end if;
    if public.claim_invite(invite->>'code','','') is not null then raise exception 'Missing recipient name accepted'; end if;
    perform public.resolve_parent_profile('Alex','Rivera');
    perform public.update_parent_profile('Lex','');
    accepted := public.claim_invite(invite->>'code','Stale','Name');
    if accepted->>'status' <> 'approved' or public.get_memberships()->0->>'family_id' <> family::text
       or public.get_memberships()->0->>'first_name' <> 'Lex'
       or public.get_memberships()->0->>'display_name' <> 'Lex'
       or (select count(*) from tw_private.records where family_id=family and id=child and kind='child') <> 1
       or public.can_offer_setup_invitation(family) then raise exception 'Recipient profile or family changed'; end if;
    if public.claim_invite(invite->>'code','Lex','')->>'member_id' <> accepted->>'member_id' then raise exception 'Repeated join created another membership'; end if;
    perform set_config('request.jwt.claim.sub',organizer::text,true);
    if public.can_offer_setup_invitation(family) or public.parent_invitation_delivery_status(family)->>'status' <> 'joined'
       then raise exception 'Joined family still offered invitation'; end if;
end $$;
rollback;
