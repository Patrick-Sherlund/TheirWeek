-- Run as the operator of a disposable migrated database. No message is sent.
begin;
do $$
declare
    parent uuid := gen_random_uuid();
    recipient uuid := gen_random_uuid();
    other_user uuid := gen_random_uuid();
    family uuid; operation uuid := gen_random_uuid(); invitation jsonb; again jsonb; replacement jsonb; claim jsonb;
begin
    if has_function_privilege('anon','public.prepare_parent_invitation(uuid,uuid)','execute') then raise exception 'Public issuance'; end if;
    if has_function_privilege('anon','public.create_family(text,text,text,text)','execute')
       or has_function_privilege('anon','public.claim_invite(text,text,text)','execute') then raise exception 'Public profile updates'; end if;
    insert into auth.users(id) values(parent),(recipient),(other_user);
    insert into tw_private.pilot_organizers(user_id) values(parent);
    perform set_config('request.jwt.claim.sub',parent::text,true);
    family := public.create_family('Fixture','America/Chicago',' Parent A ',' Tester ');
    if public.get_memberships()->0->>'first_name' is distinct from 'Parent A' then raise exception 'Missing organizer given name'; end if;
    invitation := public.prepare_parent_invitation(family,operation);
    again := public.prepare_parent_invitation(family,operation);
    if invitation <> again or invitation->>'code' !~ '^[A-HJ-NP-Z2-9]{12}$' or
       (invitation->>'expires_at')::timestamptz not between now()+interval '23 hours' and now()+interval '25 hours'
       then raise exception 'Unstable invitation or unexpected expiry'; end if;
    if (select count(*) from tw_private.invites where family_id=family) <> 1 then raise exception 'Duplicate issue'; end if;
    update tw_private.invites set expires_at=now()-interval '1 second' where id=(invitation->>'id')::uuid;
    begin
        perform public.prepare_parent_invitation(family,operation);
        raise exception 'Expected expired request to be denied' using errcode='XX000';
    exception when raise_exception then null; end;
    invitation := public.prepare_parent_invitation(family,gen_random_uuid());
    replacement := public.prepare_parent_invitation(family,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',other_user::text,true);
    begin
        perform public.prepare_parent_invitation(family,gen_random_uuid());
        raise exception 'Expected unrelated caller to be denied' using errcode='XX000';
    exception when insufficient_privilege then null; end;
    perform set_config('request.jwt.claim.sub',recipient::text,true);
    if public.claim_invite(invitation->>'code','Wrong obsolete contact') is not null then raise exception 'Replaced code still works'; end if;
    if public.preview_family_invitation(replacement->>'code') is distinct from jsonb_build_object('kind','request')
        or public.list_my_requests() <> '[]'::jsonb or public.get_memberships() <> '[]'::jsonb
        then raise exception 'Opening a regular family invitation changed the join flow'; end if;
    claim := public.claim_invite(replacement->>'code',' María José ',' O’Connor ');
    perform public.claim_invite(replacement->>'code','María','José O’Connor');
    if claim->>'status' <> 'pending' or claim->>'role' <> 'parent' or (claim->>'phrase') is null or
       jsonb_array_length(public.get_memberships()) <> 0 then raise exception 'Unexpected membership before approval'; end if;
    perform set_config('request.jwt.claim.sub',parent::text,true);
    perform public.decide_invite((claim->>'id')::uuid,true);
    if not exists (select 1 from jsonb_array_elements(public.family_members(family)) item
                   where item->>'user_id' = recipient::text and item->>'first_name' = 'María José'
                   and item->>'display_name' = 'María José O’Connor') then raise exception 'Missing approved profile'; end if;
    perform set_config('request.jwt.claim.sub',recipient::text,true);
    if public.get_memberships()->0->>'role' <> 'parent' then raise exception 'Approved co-parent has wrong role'; end if;
    begin
        perform public.prepare_parent_invitation(family,gen_random_uuid());
        raise exception 'Expected occupied seat to be denied' using errcode='XX000';
    exception when raise_exception then null; end;
end $$;
rollback;
