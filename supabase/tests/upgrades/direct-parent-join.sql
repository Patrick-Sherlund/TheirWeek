-- Run on a disposable database migrated through 20261126000300. Exercise
-- the actual pre-upgrade claim command and the data conversion as shipped.
begin;
create temporary table legacy_claims (scenario text, sender uuid, claimant uuid, family uuid, invite uuid);
do $$
declare scenario text; sender uuid; claimant uuid; family uuid; invite jsonb; lease uuid; email text;
begin
    foreach scenario in array array['explicit', 'wrong_account', 'unconfirmed', 'late_confirmation', 'subsequent_account_edit', 'no_phrase',
                                    'no_delivery', 'expired', 'withdrawn', 'unopened', 'competing_claims', 'approved_original',
                                    'approved_replacement', 'approved_later_seat', 'approved_other_email'] loop
        sender := gen_random_uuid(); claimant := gen_random_uuid();
        email := claimant::text || '@example.test';
        insert into auth.users(id,email,email_confirmed_at,updated_at) values
            (sender,sender::text || '@example.test',now()-interval '1 day',now()-interval '1 day'),
            (claimant,case when scenario in ('wrong_account','approved_other_email') then 'other-' || email else email end,
             case when scenario <> 'unconfirmed' then now()-interval '1 day' end,
             case when scenario = 'subsequent_account_edit' then now() else now()-interval '1 day' end);
        insert into tw_private.pilot_organizers(user_id) values(sender);
        perform set_config('request.jwt.claim.sub',sender::text,true);
        family := public.create_family('Legacy ' || scenario,'America/Chicago','Patrick','Tester');
        invite := public.prepare_parent_invitation_email(family,gen_random_uuid(),'Alexis','Tester',email);
        lease := (public.start_parent_invitation_delivery((invite->>'id')::uuid,sender,'from@example.test')->>'lease')::uuid;
        if scenario <> 'no_delivery' then
            perform public.finish_parent_invitation_delivery((invite->>'id')::uuid,lease,'fixture-' || scenario,false);
        end if;
        perform set_config('request.jwt.claim.sub',claimant::text,true);
        if scenario <> 'unopened' and
            public.claim_invite(invite->>'code','Alexis','Tester')->>'status' is distinct from 'pending'
            then raise exception 'Old client did not create pending claim for %', scenario; end if;
        if scenario='no_phrase' then update tw_private.invites set phrase=null where id=(invite->>'id')::uuid;
        elsif scenario='late_confirmation' then
            update tw_private.invites set created_at=now()-interval '2 days' where id=(invite->>'id')::uuid;
        elsif scenario='subsequent_account_edit' then
            update tw_private.invites set created_at=now()-interval '1 hour' where id=(invite->>'id')::uuid;
        elsif scenario='expired' then update tw_private.invites set expires_at=now()-interval '1 minute' where id=(invite->>'id')::uuid;
        elsif scenario like 'approved_%' then
            perform set_config('request.jwt.claim.sub',sender::text,true);
            perform public.decide_invite((invite->>'id')::uuid,true);
            if scenario='approved_later_seat' then
                update tw_private.invites set created_at=now()-interval '2 days',expires_at=now()-interval '1 day'
                    where id=(invite->>'id')::uuid;
            elsif scenario='approved_replacement' then
                update tw_private.invites set created_at=now()-interval '2 hours' where id=(invite->>'id')::uuid;
                insert into tw_private.members(family_id,user_id,role,display_name,joined_at,ended_at)
                    values(family,claimant,'parent','Alexis Tester',now()-interval '1 hour',now()-interval '15 minutes');
            end if;
        elsif scenario='withdrawn' then
            perform set_config('request.jwt.claim.sub',sender::text,true);
            perform public.decide_invite((invite->>'id')::uuid,false);
        end if;
        insert into legacy_claims values(scenario,sender,claimant,family,(invite->>'id')::uuid);
        if scenario='competing_claims' then
            claimant := gen_random_uuid(); email := claimant::text || '@example.test';
            insert into auth.users(id,email,email_confirmed_at,updated_at) values(claimant,email,now()-interval '1 day',now()-interval '1 day');
            perform set_config('request.jwt.claim.sub',sender::text,true);
            invite := public.prepare_parent_invitation_email(family,gen_random_uuid(),'Other','Tester',email);
            lease := (public.start_parent_invitation_delivery((invite->>'id')::uuid,sender,'from@example.test')->>'lease')::uuid;
            perform public.finish_parent_invitation_delivery((invite->>'id')::uuid,lease,'second-fixture',false);
            perform set_config('request.jwt.claim.sub',claimant::text,true);
            if public.claim_invite(invite->>'code','Other','Tester')->>'status' is distinct from 'pending'
                then raise exception 'Missing second stored claim'; end if;
            insert into legacy_claims values(scenario,sender,claimant,family,(invite->>'id')::uuid);
        end if;
    end loop;
end $$;

\ir ../../migrations/20261126000400_direct_parent_join.sql

do $$
declare item legacy_claims; receipt jsonb; status text; expected_status text;
begin
    for item in select * from legacy_claims loop
        perform set_config('request.jwt.claim.sub',item.claimant::text,true);
        if (jsonb_array_length(public.get_memberships())=1) <> (item.scenario='explicit' or item.scenario like 'approved_%')
            then raise exception 'Incorrect migrated membership for %', item.scenario; end if;
        perform set_config('request.jwt.claim.sub',item.sender::text,true);
        receipt := public.parent_invitation_email_status(item.family);
        status := receipt->>'status';
        expected_status := case
            when item.scenario='explicit' or item.scenario like 'approved_%' then 'joined'
            when item.scenario='expired' then 'expired'
            when item.scenario='withdrawn' then 'cancelled'
            when item.scenario='unopened' then 'sent'
            else 'needs_verification' end;
        if status is distinct from expected_status then raise exception 'Receipt for %. Expected %, got %', item.scenario,expected_status,status; end if;
        if item.scenario like 'approved_%' then
            perform set_config('request.jwt.claim.sub',item.claimant::text,true);
            receipt := public.claim_invite(receipt->>'code','Alexis','Tester');
            if item.scenario='approved_original' then
                if receipt->>'member_id' is distinct from public.get_memberships()->0->>'member_id'
                    then raise exception 'Approved invite failed to recover the original active seat'; end if;
            elsif receipt is not null then
                raise exception 'Previously approved invite could identify an ambiguous seat for %', item.scenario;
            end if;
        elsif status='needs_verification' then
            begin
                perform public.decide_invite(item.invite,true);
                raise exception 'An ambiguous old claim could be approved' using errcode='XX000';
            exception when insufficient_privilege or raise_exception then null; end;
            if public.list_invites(item.family) <> '[]'::jsonb then raise exception 'Ambiguous direct invite appeared in approvals'; end if;
            if item.scenario='no_phrase' then
                perform set_config('request.jwt.claim.sub',item.claimant::text,true);
                status := public.claim_invite(receipt->>'code','Alexis','Tester')->>'status';
                if status is distinct from 'approved' or public.get_memberships()->0->>'family_id' is distinct from item.family::text
                    then raise exception 'A fresh verified Join could not resolve an ambiguous old claim'; end if;
            end if;
        end if;
    end loop;
end $$;
rollback;
