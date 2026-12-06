-- Keep family/person IDs and the original display names on the wire for older clients.
create function tw_private.person_given_name(given text, legacy text)
returns text language sql immutable set search_path = '' as $$
    select case
        when tw_private.recorded_person_name(given) is not null and given !~ '[@[:cntrl:]]'
            then btrim(given)
        when tw_private.recorded_person_name(legacy) is not null
            and btrim(legacy) !~ '[@[:space:][:cntrl:]]'
            and btrim(legacy) ~ '[^[:digit:][:punct:][:space:]]'
            and legacy not like '%://%'
            and btrim(legacy) !~* '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$'
            then btrim(legacy)
    end
$$;
revoke all on function tw_private.person_given_name(text,text) from public,anon,authenticated;

-- A legacy membership can predate a reliable given name on the parent's own profile.
create or replace view tw_private.member_details as
    select m.family_id, m.user_id, m.id as member_id, m.role, m.display_name,
           f.name as family_name, f.time_zone,
           coalesce(tw_private.person_given_name(p.first_name,null), m.first_name) as first_name
    from tw_private.members m join tw_private.families f on f.id = m.family_id
    left join tw_private.parent_profiles p on m.role = 'parent' and p.user_id = m.user_id
    where m.ended_at is null;

-- The claimant's name goes to the same authorized participants as the matching phrase.
create or replace function tw_private.request_json(i tw_private.invites) returns jsonb language sql stable set search_path = '' as $$
    select jsonb_build_object('id',i.id,'role',i.role,'display_name',i.display_name,'phrase',i.phrase,
        'status',case when i.expires_at <= now() and i.status in ('open','pending') then 'expired' else i.status end)
        || jsonb_strip_nulls(jsonb_build_object('first_name',i.first_name))
$$;

-- Resolve the original author's membership, even after departure and re-enrollment.
-- The historical display name and existing authorization of the update stay intact.
create or replace function tw_private.record_json(r tw_private.records, m tw_private.members)
returns jsonb language sql stable set search_path = '' as $$
    select tw_private.record_json_without_initial_review(r,m) || coalesce((
        select jsonb_build_object('initial_rotation_review_id',i.initial_review_id)
        from tw_private.custody_setup_items i where r.kind='proposal' and i.record_id=r.id and i.initial_review_id is not null
    ), '{}'::jsonb) || coalesce((
        select jsonb_strip_nulls(jsonb_build_object('author_first_name',
            tw_private.person_given_name(coalesce(tw_private.person_given_name(p.first_name,null),a.first_name), n.display_name)))
        from tw_private.members a join tw_private.update_author_names n on n.record_id = r.id
        left join tw_private.parent_profiles p on a.role='parent' and a.ended_at is null and p.user_id=a.user_id
        where r.kind in ('meal','school','story') and a.id=r.author_membership and a.family_id=r.family_id and a.user_id=r.author
    ), '{}'::jsonb)
$$;

-- Only a newly issued delivery captures the sender name. Retries reuse the original payload.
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
        select coalesce(tw_private.person_given_name(m.first_name,m.display_name),'A parent') into strict given
            from tw_private.member_details m where m.member_id=actor.id;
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

-- The name entry in schedule setup is available when a legacy display label
-- cannot identify a given name. An explicit entry preserves that legacy label.
create or replace function public.set_missing_parent_name(p_family_id uuid, p_first_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    member tw_private.members := tw_private.parent(p_family_id);
    given text := tw_private.person_given_name(p_first_name,null);
    existing text;
begin
    if given is null or length(given) > 100 then
        raise exception 'Enter a first name of 100 characters or fewer';
    end if;
    select * into strict member from tw_private.members m
        where m.id=member.id and m.ended_at is null and m.role='parent' for update;
    select tw_private.person_given_name(m.first_name,m.display_name) into existing
        from tw_private.member_details m where m.member_id=member.id;
    if existing is null then
        update tw_private.members set first_name=given,
            display_name=coalesce(tw_private.recorded_person_name(display_name),given) where id=member.id;
    elsif existing <> given then
        raise exception 'This parent already has a name';
    end if;
    return (select to_jsonb(d) from tw_private.member_details d where d.member_id=member.id);
end $$;
