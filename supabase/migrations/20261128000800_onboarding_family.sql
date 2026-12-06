-- An onboarding retry may reuse its own creation. A membership gained through
-- an invitation or another workflow is a different destination for a child draft.
create table tw_private.onboarding_family_operations (
    user_id uuid not null references auth.users(id) on delete cascade,
    operation_id uuid not null,
    -- Retain the membership identifier after departure or family deletion.
    -- A retry of that old submission must not provision a new household.
    member_id uuid not null,
    primary key (user_id, operation_id)
);
alter table tw_private.onboarding_family_operations enable row level security;
revoke all on tw_private.onboarding_family_operations from public, anon, authenticated;

create function public.ensure_onboarding_family(p_operation_id uuid, p_time_zone text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
    caller uuid := tw_private.actor();
    family uuid;
    original_member uuid;
    current_member uuid;
    profile tw_private.parent_profiles;
begin
    if p_operation_id is null then raise exception 'Missing family setup operation'; end if;
    -- Use create_family's per-organizer lock before inspecting its creation history.
    perform pg_advisory_xact_lock(hashtextextended(caller::text, 0));
    -- Addressed acceptance locks this row before it inserts the membership.
    perform 1 from auth.users where id = caller for update;

    if exists (
        select 1 from tw_private.invites i
        where i.claimed_by = caller and i.status = 'pending' and i.expires_at > now()
    ) or exists (
        select 1 from auth.users u
        join tw_private.parent_invitation_emails e on lower(trim(e.email)) = lower(trim(u.email))
        join tw_private.invites i on i.id = e.invite_id
        join tw_private.families f on f.id = i.family_id
        where u.id = caller and tw_private.can_join_addressed_family(i, e, f, caller)
    ) then
        raise exception 'Review your family invitation before continuing setup.' using errcode = '42501';
    end if;

    select member_id into original_member from tw_private.onboarding_family_operations
    where user_id = caller and operation_id = p_operation_id;
    select m.family_id, m.id into family, current_member from tw_private.members m
    where m.user_id = caller and m.role = 'parent' and m.ended_at is null
      and exists (select 1 from tw_private.onboarding_family_operations prior
                  where prior.user_id = caller and prior.member_id = m.id)
      and not exists (select 1 from tw_private.members other where other.user_id = caller
                      and other.ended_at is null and other.family_id <> m.family_id);
    if original_member is not null and original_member is distinct from current_member then
        raise exception 'Your family changed. Reopen setup in your current family.' using errcode = '42501';
    end if;
    if family is null then
        if exists (select 1 from tw_private.members where user_id = caller and ended_at is null) then
            raise exception 'Your family changed. Reopen setup in your current family.' using errcode = '42501';
        end if;
        select * into profile from tw_private.parent_profiles where user_id = caller;
        if profile.first_name is null then raise exception 'Complete your parent profile first.'; end if;
        -- Existing pilot/provider eligibility, creation limits, and zone validation
        -- run inside this same transaction. Only initial creation uses the phone zone.
        family := public.create_family('Family calendar', p_time_zone, profile.first_name, profile.last_name);
        select id into strict current_member from tw_private.members
        where family_id = family and user_id = caller and ended_at is null;
    end if;
    if original_member is null then
        insert into tw_private.onboarding_family_operations(user_id, operation_id, member_id)
        values (caller, p_operation_id, current_member);
    end if;
    return family;
end $$;
revoke all on function public.ensure_onboarding_family(uuid,text) from public, anon, authenticated;
grant execute on function public.ensure_onboarding_family(uuid,text) to authenticated;
