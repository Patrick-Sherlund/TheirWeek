-- Run after migrations in a disposable database. Exercise two signed-in parents
-- with different JWT subjects through invitation delivery, preview, and explicit joining.
begin;
do $$
declare
    sender uuid := gen_random_uuid(); recipient uuid := gen_random_uuid(); stranger uuid := gen_random_uuid();
    op uuid := gen_random_uuid(); second_op uuid := gen_random_uuid(); f uuid; legacy jsonb; invite jsonb; sent jsonb; attempt jsonb; claim jsonb; iid uuid;
begin
    if has_function_privilege('authenticated','public.finish_parent_invitation_delivery(uuid,uuid,text,boolean)','execute') or
       has_function_privilege('authenticated','public.start_parent_invitation_delivery(uuid,uuid,text)','execute') or
       has_function_privilege('anon','public.prepare_parent_invitation_email(uuid,uuid,text,text,text)','execute') or
       has_function_privilege('anon','public.parent_invitation_email_status(uuid)','execute') or
       has_function_privilege('anon','public.preview_family_invitation(text)','execute') then raise exception 'Invitation grants'; end if;
    insert into auth.users(id,email,email_confirmed_at) values
        (sender,'patrick@example.test',now()),(recipient,'Alexis+Family@example.test',null),
        (stranger,'alexis@example.test',now());
    insert into tw_private.pilot_organizers(user_id) values(sender);
    perform set_config('request.jwt.claim.sub', sender::text, true);
    f := public.create_family('Email fixture','America/Chicago','Patrick','Tester');
    -- An older membership can have a viewer-relative label and an authoritative account profile.
    perform public.resolve_parent_profile('Patrick','Tester');
    update tw_private.members set first_name = 'You' where family_id = f and user_id = sender;
    legacy := public.prepare_parent_invitation(f,gen_random_uuid());
    invite := public.prepare_parent_invitation_email(f,op,'Alexis','Tester','alexis+family@example.test');
    iid := (invite->>'id')::uuid;
    if invite->>'status' <> 'unsent' or public.parent_invitation_email_status(f) is not null then raise exception 'Premature sent status'; end if;
    if public.prepare_parent_invitation_email(f,op,'Alexis','Tester','alexis+family@example.test') <> invite or
       public.prepare_parent_invitation_email(f,second_op,'Alexis','Tester','alexis+family@example.test') <> invite then raise exception 'Duplicate issue'; end if;
    if public.prepare_parent_invitation_email(f,gen_random_uuid(),'','','Alexis+Family@example.test') <> invite or
       (select share_setup_calendar from tw_private.parent_invitation_emails where invite_id=iid) then
        raise exception 'Email-only retry replaced a legacy invitation or added a sharing intent';
    end if;
    begin
        perform public.prepare_parent_invitation_email(f,op,'Alexis','Tester','changed@example.test');
        raise exception 'Operation reused with different address' using errcode='XX000';
    exception when raise_exception then null; end;
    perform set_config('request.jwt.claim.sub', stranger::text, true);
    begin
        perform public.prepare_parent_invitation_email(f,gen_random_uuid(),'Alexis','Tester','wrong@example.test');
        raise exception 'Unrelated parent may issue' using errcode='XX000';
    exception when insufficient_privilege then null; end;
    begin
        perform public.parent_invitation_email_status(f);
        raise exception 'Unrelated caller may read address' using errcode='XX000';
    exception when insufficient_privilege then null; end;
    if public.claim_invite(legacy->>'code','Legacy','Recipient')->>'status' is distinct from 'pending' then raise exception 'Legacy code was invalidated'; end if;
    perform set_config('request.jwt.claim.sub', sender::text, true);
    attempt := public.start_parent_invitation_delivery(iid,sender,'family@example.test');
    if attempt->>'template_version' is distinct from '3' or attempt->>'sender' <> 'Patrick' or public.start_parent_invitation_delivery(iid,sender,'test@example.test')->>'busy' is distinct from 'true' then raise exception 'No send lease'; end if;
    -- Definite refusal: a parent can retry the SAME invitation after quota reset.
    perform public.finish_parent_invitation_delivery(iid,(attempt->>'lease')::uuid,null,true);
    update tw_private.invites set expires_at = now()-interval '1 minute' where id = iid;
    invite := public.prepare_parent_invitation_email(f,op,'Alexis','Tester','alexis+family@example.test');
    if invite->>'id' <> iid::text or (invite->>'expires_at')::timestamptz <= now() then raise exception 'Quota retry changed the invite'; end if;
    attempt := public.start_parent_invitation_delivery(iid,sender,'family@example.test');
    -- A lost response cannot extend the 24h provider key retention window.
    perform public.finish_parent_invitation_delivery(iid,(attempt->>'lease')::uuid,null,false);
    update tw_private.parent_invitation_emails set first_dispatch = now()-interval '24 hours' where invite_id = iid;
    begin
        perform public.start_parent_invitation_delivery(iid,sender,'family@example.test');
        raise exception 'Unknown delivery was replayed past dedup window' using errcode='XX000';
    exception when raise_exception then null; end;
    update tw_private.parent_invitation_emails set first_dispatch = now()-interval '1 hour' where invite_id = iid;
    attempt := public.start_parent_invitation_delivery(iid,sender,'new@example.test');
    if attempt->>'from' <> 'family@example.test' or attempt->>'uncertain' <> 'true' then raise exception 'Provider retry changed payload'; end if;
    perform public.finish_parent_invitation_delivery(iid,(attempt->>'lease')::uuid,'provider-fixture',false);
    sent := public.parent_invitation_email_status(f);
    if sent->>'status' <> 'sent' or sent->>'id' <> iid::text or sent->>'email' <> 'alexis+family@example.test' then raise exception 'Missing accepted delivery'; end if;
    if public.start_parent_invitation_delivery(iid,sender,'family@example.test')->>'sent' is distinct from 'true' then raise exception 'Sent operation can be resubmitted'; end if;
    perform set_config('request.jwt.claim.sub',stranger::text,true);
    if public.preview_family_invitation(sent->>'code') is not null
        or public.claim_invite(sent->>'code','Alexis','Tester') is not null
        or public.claim_invite(sent->>'code','Alexis Tester') is not null
        or public.get_memberships() <> '[]'::jsonb then raise exception 'Wrong account could join'; end if;
    perform set_config('request.jwt.claim.sub',recipient::text,true);
    if public.preview_family_invitation(sent->>'code') is not null
        or public.claim_invite(sent->>'code','Alexis','Tester') is not null
        or public.get_memberships() <> '[]'::jsonb then raise exception 'An unconfirmed address could join'; end if;
    update auth.users set email_confirmed_at=now() where id=recipient;
    if public.preview_family_invitation(sent->>'code')->>'kind' is distinct from 'direct'
        or public.preview_family_invitation(sent->>'code')->>'family_id' is distinct from f::text
        or public.get_memberships() <> '[]'::jsonb
        or not exists(select 1 from tw_private.invites where id=iid and status='open' and claimed_by is null)
        then raise exception 'Opening the direct link changed the invitation'; end if;
    -- A link preview cannot authorize a later tap after the invitation expires or is withdrawn.
    update tw_private.invites set expires_at=now()-interval '1 second' where id=iid;
    if public.claim_invite(sent->>'code','Alexis','Tester') is not null
        or public.preview_family_invitation(sent->>'code') is not null
        then raise exception 'Expired invitation was redeemable'; end if;
    update tw_private.invites set expires_at=now()+interval '10 minutes', status='cancelled' where id=iid;
    if public.claim_invite(sent->>'code','Alexis Tester') is not null
        or public.preview_family_invitation(sent->>'code') is not null
        or public.get_memberships() <> '[]'::jsonb then raise exception 'Revoked invitation was redeemable'; end if;
    update tw_private.invites set status='open' where id=iid;
    claim := public.claim_invite(sent->>'code','Alexis','Tester');
    if claim->>'id' is distinct from iid::text or claim->>'status' is distinct from 'approved'
        or claim->>'family_id' is distinct from f::text or claim->>'member_id' is null
        or public.get_memberships()->0->>'member_id' is distinct from claim->>'member_id'
        or public.get_memberships()->0->>'first_name' is distinct from 'Alexis'
        or public.get_memberships()->0->>'role' is distinct from 'parent'
        then raise exception 'Join did not activate the intended family membership'; end if;
    if public.claim_invite(sent->>'code','Alexis Tester')->>'member_id' is distinct from claim->>'member_id'
        or jsonb_array_length(public.get_memberships()) <> 1 then raise exception 'Retry changed the membership'; end if;
    if public.list_my_requests() <> '[]'::jsonb or public.parent_invitation_email_status(f) is not null
        then raise exception 'Recipient saw another request or the sender receipt'; end if;
    -- Redeeming a response lost after commit still identifies the original membership.
    update tw_private.invites set expires_at=now()-interval '1 second' where id=iid;
    if public.claim_invite(sent->>'code','Alexis','Tester')->>'member_id' is distinct from claim->>'member_id'
        then raise exception 'Committed join lost on retry after expiry'; end if;
    perform set_config('request.jwt.claim.sub',sender::text,true);
    if public.prepare_parent_invitation_email(f,second_op,'Alexis','Tester','alexis+family@example.test')->>'status' is distinct from 'joined'
        or public.parent_invitation_email_status(f)->>'status' is distinct from 'joined'
        or public.parent_invitation_email_status(f)->>'accepted_member_id' is distinct from claim->>'member_id'
        then raise exception 'Missing joined receipt'; end if;
    if exists(select 1 from jsonb_array_elements(public.list_invites(f)) row where row->>'id'=iid::text)
        then raise exception 'Direct joins appeared in the approval queue'; end if;
    perform set_config('request.jwt.claim.sub',recipient::text,true);
    perform public.leave_family(f);
    if public.claim_invite(sent->>'code','Alexis Tester') is not null or public.get_memberships() <> '[]'::jsonb
        then raise exception 'Old join restored access after leaving'; end if;
end $$;
rollback;
