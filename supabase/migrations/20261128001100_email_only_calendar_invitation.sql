-- An existing invitation keeps its original delivery payload and sharing intent.
alter table tw_private.parent_invitation_emails
    add column share_setup_calendar boolean not null default false;

create or replace function public.prepare_parent_invitation_email(p_family_id uuid, p_request_id uuid,
    p_first_name text, p_last_name text, p_email text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    actor tw_private.members;
    family tw_private.families;
    i tw_private.invites;
    e tw_private.parent_invitation_emails;
    given text;
    email_only boolean := coalesce(trim(p_first_name), '') = '' and coalesce(trim(p_last_name), '') = '';
begin
    select * into strict family from tw_private.families where id = p_family_id for update;
    actor := tw_private.parent(p_family_id);
    p_first_name := coalesce(trim(p_first_name), '');
    p_last_name := coalesce(trim(p_last_name), '');
    p_email := trim(p_email);
    if p_request_id is null or (not email_only and (p_first_name = '' or p_last_name = ''))
        or length(p_first_name || ' ' || p_last_name) > 100
        or concat(p_first_name, p_last_name) ~ '[[:cntrl:]]' or p_email is null
        or octet_length(p_email) > 254 or p_email !~ '^[^@[:space:][:cntrl:]]+@[^@[:space:][:cntrl:]]+[.][^@[:space:][:cntrl:]]+$'
    then raise exception 'Invalid invitation contact'; end if;
    select existing.* into e from tw_private.parent_invitation_email_operations op
        join tw_private.parent_invitation_emails existing on existing.invite_id = op.invite_id
        where op.issuer = actor.id and op.request_id = p_request_id for update of existing;
    if not found then
        select existing.* into e from tw_private.parent_invitation_emails existing
            join tw_private.invites open_invite on open_invite.id = existing.invite_id
            where existing.issuer = actor.id and lower(existing.email) = lower(p_email)
                and (email_only or (existing.first_name = p_first_name and existing.last_name = p_last_name))
                and open_invite.status in ('open', 'pending')
                and (open_invite.expires_at > now() or
                     (existing.first_dispatch is not null and existing.provider_id is null))
            order by open_invite.created_at desc limit 1 for update of existing;
    end if;
    if found then
        if lower(e.email) <> lower(p_email) or
           (not email_only and (e.first_name, e.last_name) is distinct from (p_first_name, p_last_name)) then
            raise exception 'This delivery ID belongs to a different contact';
        end if;
        select * into strict i from tw_private.invites where id = e.invite_id for update;
        if e.provider_id is null and i.status = 'open' and i.expires_at <= now() then
            -- A quota refusal or another definite rejection sent no email. On
            -- explicit retry renew that same unused code, subject to seat checks.
            if e.first_dispatch is not null then
                raise exception 'The delivery window has closed. Check the invitation before sending again.';
            end if;
            update tw_private.invites set expires_at = now() + interval '24 hours' where id = i.id returning * into i;
        end if;
    else
        -- No provider request is outstanding after a definite refusal. A
        -- newly submitted destination can replace that unused addressed code.
        update tw_private.invites unused set status = 'cancelled'
        from tw_private.parent_invitation_emails delivery
        where unused.id = delivery.invite_id and unused.family_id = family.id
          and unused.issuer = actor.id and unused.status = 'open'
          and delivery.first_dispatch is null and delivery.provider_id is null and delivery.lease is null;
        -- One open co-parent seat. Serialize competing email sends on the family
        -- row; an old, unaddressed code can still be reused by its original request.
        if exists (
            select 1 from tw_private.invites open_invite
            left join tw_private.parent_invitation_emails delivery on delivery.invite_id = open_invite.id
            where open_invite.family_id = family.id and open_invite.role = 'parent'
              and open_invite.status in ('open','pending') and open_invite.expires_at > now()
              and (email_only or delivery.invite_id is not null)
              and open_invite.digest <> tw_private.code_digest(tw_private.parent_invitation_code(family.id, actor.id, p_request_id))
        ) then
            raise exception 'A co-parent invitation is already open. Review it in Family settings.';
        end if;
        given := coalesce(tw_private.recorded_person_name(actor.first_name),
                          (regexp_split_to_array(tw_private.recorded_person_name(actor.display_name), '[[:space:]]+'))[1]);
        if given is null or given ~ '[[:cntrl:]]' then
            raise exception 'Add a first name in Family before sending.';
        end if;
        i := tw_private.prepare_addressed_parent_invite(family.id, actor.id, p_request_id, false);
        insert into tw_private.parent_invitation_emails(invite_id, issuer, request_id, first_name, last_name, email, sender_first_name, share_setup_calendar)
        values (i.id, actor.id, p_request_id, trim(p_first_name), trim(p_last_name), p_email, given, email_only) returning * into e;
    end if;
    insert into tw_private.parent_invitation_email_operations(issuer,request_id,invite_id)
        values (actor.id,p_request_id,i.id) on conflict (issuer,request_id) do nothing;
    if e.provider_id is not null or i.status <> 'open' then return tw_private.parent_email_receipt(i, e); end if;
    if family.parent_departed or (select count(*) from tw_private.members
        where family_id = family.id and role = 'parent' and ended_at is null) >= 2 then
        raise exception 'A co-parent invitation is unavailable for this family';
    end if;
    return tw_private.parent_email_receipt(i, e);
end $$;

create or replace function tw_private.accept_addressed_parent(i tw_private.invites, e tw_private.parent_invitation_emails,
    f tw_private.families, caller uuid, display text, given text)
returns jsonb language plpgsql set search_path = '' as $$
declare member_id uuid; profile tw_private.parent_profiles;
begin
    perform 1 from auth.users where id = caller for share;
    if not coalesce(tw_private.can_join_addressed_family(i,e,f,caller), false)
        or i.expires_at <= clock_timestamp() then return null; end if;
    select * into profile from tw_private.parent_profiles where user_id = caller for share;
    if profile.first_name is not null then
        given := profile.first_name;
        display := concat_ws(' ', profile.first_name, profile.last_name);
    else
        -- Older clients may supply their own name on Join. Sender-entered
        -- contact names and destination addresses never initialize membership.
        display := nullif(trim(display), '');
        given := nullif(trim(given), '');
        if not e.share_setup_calendar and given is null then
            given := (regexp_split_to_array(display, '[[:space:]]+'))[1];
        end if;
    end if;
    if display is null or given is null or length(display) not between 1 and 100
       or length(given) not between 1 and 100 then return null; end if;
    insert into tw_private.members(family_id,user_id,role,display_name,first_name)
        values (f.id,caller,'parent',display,given) returning id into member_id;
    update tw_private.invites set claimed_by = caller, display_name = display, first_name = given,
        phrase = null, status = 'approved' where id = i.id returning * into i;
    update tw_private.parent_invitation_emails set accepted_member_id = member_id where invite_id = i.id;
    return tw_private.request_json(i) || jsonb_build_object('family_id',f.id,'member_id',member_id);
end $$;

create function public.can_offer_setup_invitation(p_family_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
    select exists (
        select 1 from tw_private.onboarding_family_operations op
        join tw_private.members m on m.id = op.member_id and m.user_id = op.user_id
        join tw_private.families f on f.id = m.family_id
        where op.user_id = tw_private.actor() and f.id = p_family_id and not f.parent_departed
          and m.role = 'parent' and m.ended_at is null
          and not exists (
              select 1 from tw_private.members other where other.family_id = f.id
                and other.role = 'parent' and other.ended_at is null and other.id <> m.id)
          and not exists (
              select 1 from tw_private.invites i where i.family_id = f.id and i.role = 'parent'
                and i.status in ('open','pending') and i.expires_at > now())
    )
$$;
revoke all on function public.can_offer_setup_invitation(uuid) from public, anon, authenticated;
grant execute on function public.can_offer_setup_invitation(uuid) to authenticated;

-- Older clients only recognize confirmed receipts. The calendar sheet also
-- needs the original request ID if a different phone lost its delivery reply.
create function public.parent_invitation_delivery_status(p_family_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
    parent tw_private.members := tw_private.parent(p_family_id);
    confirmed jsonb := public.parent_invitation_email_status(p_family_id);
    outstanding jsonb;
begin
    if confirmed->>'status' = 'joined' and exists (
        select 1 from tw_private.members m where m.id = (confirmed->>'accepted_member_id')::uuid
          and m.family_id = p_family_id and m.role = 'parent' and m.ended_at is null
    ) then return confirmed; end if;
    select tw_private.parent_email_receipt(i, e) ||
        case when i.status = 'open' and e.first_dispatch is not null and e.provider_id is null
             then '{"status":"unsent"}'::jsonb else '{}'::jsonb end into outstanding
    from tw_private.invites i join tw_private.parent_invitation_emails e on e.invite_id = i.id
    where e.issuer = parent.id and i.status in ('open','pending')
      and (i.expires_at > now() or (i.status = 'open' and e.first_dispatch is not null and e.provider_id is null))
    order by (i.expires_at > now()) desc, (e.provider_id is not null) desc, i.created_at desc, i.id limit 1;
    return coalesce(outstanding, confirmed);
end $$;
revoke all on function public.parent_invitation_delivery_status(uuid) from public, anon, authenticated;
grant execute on function public.parent_invitation_delivery_status(uuid) to authenticated;
