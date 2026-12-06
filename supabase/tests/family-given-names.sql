begin;
do $$
declare
    organizer uuid := gen_random_uuid();
    guest uuid := gen_random_uuid();
    family uuid;
    code text;
    request uuid;
    invitation jsonb;
    receipt jsonb;
    story jsonb;
begin
    if tw_private.person_given_name('Mary Ann','Mary Ann Winters') is distinct from 'Mary Ann'
       or tw_private.person_given_name('Jean-Luc','Jean-Luc Long') is distinct from 'Jean-Luc'
       or tw_private.person_given_name(null,'Pat') is distinct from 'Pat'
       or tw_private.person_given_name(null,'Mary Ann Winters') is not null
       or tw_private.person_given_name(null,'relay@privaterelay.appleid.com') is not null
       or tw_private.person_given_name('You','Me') is not null then raise exception 'Unreliable given name'; end if;
    insert into auth.users(id) values (organizer),(guest);
    insert into tw_private.pilot_organizers(user_id) values(organizer);
    perform set_config('request.jwt.claim.sub',organizer::text,true);
    family := public.create_family('Name fixture','UTC','Display Only');
    invitation := public.prepare_parent_invitation_email(family,gen_random_uuid(),'','','alexis@example.test');
    if (select sender_first_name from tw_private.parent_invitation_emails where invite_id=(invitation->>'id')::uuid)
         is distinct from 'A parent' then raise exception 'Guessed the invitation sender name'; end if;

    -- The account profile may have been completed after joining using a display label.
    perform public.resolve_parent_profile('Mary Ann','Winters');
    if public.get_memberships()->0->>'first_name' is distinct from 'Mary Ann'
       or public.get_memberships()->0->>'display_name' is distinct from 'Display Only' then
        raise exception 'Did not read the original parent and their structured profile'; end if;
    story := public.put_record(family,gen_random_uuid(),'story','{"status":"published","caption":"Mary Ann Winters"}','{}',0,gen_random_uuid());
    if story->>'author_first_name' is distinct from 'Mary Ann' or story#>>'{payload,caption}' is distinct from 'Mary Ann Winters'
       or story->>'author_display_name' is distinct from 'Display Only' then raise exception 'Attribution or caption changed'; end if;

    code := public.issue_invite(family,'contributor');
    perform set_config('request.jwt.claim.sub',guest::text,true);
    request := (public.claim_invite(code,'Jean-Luc','Long')->>'id')::uuid;
    perform set_config('request.jwt.claim.sub',organizer::text,true);
    select r into receipt from jsonb_array_elements(public.list_invites(family)) r where r->>'id'=request::text;
    if receipt->>'first_name' is distinct from 'Jean-Luc' or receipt->>'display_name' is distinct from 'Jean-Luc Long'
       then raise exception 'Pending claimant name lost'; end if;
    perform public.decide_invite(request,true);
    if not exists(select from jsonb_array_elements(public.family_members(family)) m where m->>'user_id'=guest::text
                  and m->>'first_name'='Jean-Luc') then raise exception 'Accepted caregiver given name lost'; end if;
end $$;
rollback;
