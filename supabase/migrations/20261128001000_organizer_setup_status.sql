-- Read onboarding eligibility without consuming an organizer enrollment or
-- claiming an invitation. ensure_onboarding_family rechecks authorization at save.
create function public.organizer_setup_status()
returns text language plpgsql stable security definer set search_path = '' as $$
declare
    caller uuid := tw_private.actor();
begin
    if exists (select 1 from tw_private.members where user_id = caller and ended_at is null) then
        return 'existing_family';
    end if;
    if exists (
        select 1 from tw_private.invites
        where claimed_by = caller and status = 'pending' and expires_at > now()
    ) or exists (
        select 1 from auth.users u
        join tw_private.parent_invitation_emails e on lower(trim(e.email)) = lower(trim(u.email))
        join tw_private.invites i on i.id = e.invite_id
        join tw_private.families f on f.id = i.family_id
        where u.id = caller and tw_private.can_join_addressed_family(i, e, f, caller)
    ) then
        return 'invitation_pending';
    end if;
    if exists (select 1 from tw_private.pilot_organizers where user_id = caller and not consumed) then
        return 'eligible';
    end if;
    if not exists (select 1 from tw_private.release_settings where public_creation)
       or not coalesce((auth.jwt()->'app_metadata'->'providers') ?| array['apple', 'google'], false) then
        return 'requires_enrollment';
    end if;
    if exists (select 1 from tw_private.creation_history
               where user_id = caller and created_at > now() - interval '30 days') then
        return 'creation_limited';
    end if;
    return 'eligible';
end $$;
revoke all on function public.organizer_setup_status() from public, anon, authenticated;
grant execute on function public.organizer_setup_status() to authenticated;
