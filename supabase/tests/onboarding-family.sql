begin;
do $$
declare
    organizer uuid := gen_random_uuid();
    invited uuid := gen_random_uuid();
    applicant uuid := gen_random_uuid();
    outsider uuid := gen_random_uuid();
    family uuid;
    operation uuid := gen_random_uuid();
    invitation jsonb;
    claim jsonb;
    code text;
begin
    if has_function_privilege('anon','public.ensure_onboarding_family(uuid,text)','execute') then
        raise exception 'Anonymous onboarding creation is exposed';
    end if;
    if has_function_privilege('anon','public.organizer_setup_status()','execute') then
        raise exception 'Anonymous organizer eligibility is exposed';
    end if;
    insert into auth.users(id,email,email_confirmed_at) values
        (organizer,'organizer@onboarding.test',now()), (invited,'invited@onboarding.test',now()),
        (applicant,'applicant@onboarding.test',now()), (outsider,'outsider@onboarding.test',now());
    insert into tw_private.pilot_organizers(user_id) values (organizer),(invited),(applicant);
    perform set_config('request.jwt.claim.sub', organizer::text, true);
    perform public.resolve_parent_profile('Ada','Lee');
    if public.organizer_setup_status() <> 'eligible'
       or exists (select 1 from tw_private.pilot_organizers where user_id = organizer and consumed)
       or exists (select 1 from tw_private.creation_history where user_id = organizer) then
        raise exception 'Checking organizer eligibility consumed enrollment or provisioned a family';
    end if;
    family := public.ensure_onboarding_family(operation,'America/New_York');
    if public.organizer_setup_status() <> 'existing_family' then
        raise exception 'A resumed organizer did not resolve to their existing membership';
    end if;
    if public.ensure_onboarding_family(operation,'Asia/Tokyo') is distinct from family
       or public.ensure_onboarding_family(gen_random_uuid(),'Europe/London') is distinct from family
       or (select count(*) from tw_private.creation_history where user_id = organizer) <> 1
       or not exists (select 1 from tw_private.families where id = family
                      and name = 'Family calendar' and time_zone = 'America/New_York') then
        raise exception 'Retry duplicated the family or changed its original zone/name';
    end if;
    update tw_private.families set name = 'Our calendar', time_zone = 'Europe/Paris' where id = family;
    if public.ensure_onboarding_family(operation,'America/New_York') is distinct from family
       or not exists (select 1 from tw_private.families where id = family
                      and name = 'Our calendar' and time_zone = 'Europe/Paris') then
        raise exception 'Retry overwrote a later family edit';
    end if;

    invitation := public.prepare_parent_invitation_email(family, gen_random_uuid(), 'Bea','Yu','invited@onboarding.test');
    update tw_private.parent_invitation_emails set provider_id = 'delivered-fixture'
        where invite_id = (invitation->>'id')::uuid;
    code := public.issue_invite(family,'viewer');
    perform set_config('request.jwt.claim.sub', applicant::text, true);
    perform public.resolve_parent_profile('Kim','');
    perform public.claim_invite(code,'Kim','');
    if public.organizer_setup_status() <> 'invitation_pending' then
        raise exception 'A pending join request was routed to organizer setup';
    end if;
    begin
        perform public.ensure_onboarding_family(operation,'America/Los_Angeles');
        raise exception 'An outstanding join request created a second family';
    exception when insufficient_privilege then
        if sqlerrm <> 'Review your family invitation before continuing setup.' then raise; end if;
    end;

    perform set_config('request.jwt.claim.sub', invited::text, true);
    perform public.resolve_parent_profile('Bea','Yu');
    if public.organizer_setup_status() <> 'invitation_pending'
       or exists (select 1 from tw_private.members where user_id = invited) then
        raise exception 'Opening onboarding obscured or accepted a delivered invitation';
    end if;
    begin
        perform public.ensure_onboarding_family(operation,'Asia/Tokyo');
        raise exception 'An addressed invitation created a family before acceptance';
    exception when insufficient_privilege then
        if sqlerrm <> 'Review your family invitation before continuing setup.' then raise; end if;
    end;
    claim := public.claim_invite(invitation->>'code','Bea','Yu');
    if public.organizer_setup_status() <> 'existing_family' or (claim->>'family_id')::uuid is distinct from family
       or not exists (select 1 from jsonb_array_elements(public.get_memberships()) m
                      where m->>'time_zone' = 'Europe/Paris' and m->>'family_name' = 'Our calendar') then
        raise exception 'Explicit join did not inherit the invited calendar';
    end if;
    begin
        perform public.ensure_onboarding_family(operation,'Asia/Tokyo');
        raise exception 'A stale child draft acquired a family obtained through an invitation';
    exception when insufficient_privilege then
        if sqlerrm <> 'Your family changed. Reopen setup in your current family.' then raise; end if;
    end;
    if exists (select 1 from tw_private.pilot_organizers where user_id in (invited,applicant) and consumed)
       or exists (select 1 from tw_private.creation_history where user_id in (invited,applicant)) then
        raise exception 'A pending or joined invite consumed an organizer slot';
    end if;
    update tw_private.members set ended_at = now() where family_id = family and user_id = organizer;
    perform set_config('request.jwt.claim.sub', organizer::text, true);
    update tw_private.pilot_organizers set consumed = false where user_id = organizer;
    begin
        perform public.ensure_onboarding_family(operation,'UTC');
        raise exception 'Replaying a disposed membership created another family';
    exception when insufficient_privilege then
        if sqlerrm <> 'Your family changed. Reopen setup in your current family.' then raise; end if;
    end;
    insert into tw_private.members(family_id,user_id,role,display_name,first_name)
        values (family,organizer,'parent','Ada Lee','Ada');
    perform set_config('request.jwt.claim.sub', organizer::text, true);
    begin
        perform public.ensure_onboarding_family(operation,'UTC');
        raise exception 'An interrupted draft reused a replacement membership';
    exception when insufficient_privilege then
        if sqlerrm <> 'Your family changed. Reopen setup in your current family.' then raise; end if;
    end;
    perform set_config('request.jwt.claim.sub', outsider::text, true);
    perform public.resolve_parent_profile('Morgan','');
    if public.organizer_setup_status() <> 'requires_enrollment' then
        raise exception 'Unenrolled user was routed to organizer setup in a closed pilot';
    end if;
    begin
        perform public.ensure_onboarding_family(operation,'UTC');
        raise exception 'An ineligible organizer created a family';
    exception when insufficient_privilege then
        if sqlerrm <> 'Family creation requires an unused pilot invitation' then raise; end if;
    end;
end $$;
rollback;
