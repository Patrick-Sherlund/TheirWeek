-- One immutable destination and delivery attempt per operation. The join code
-- is still derived from the private HMAC key, never stored in the email receipt.
create table tw_private.parent_invitation_emails (
    invite_id uuid primary key references tw_private.invites on delete cascade,
    issuer uuid not null references tw_private.members on delete cascade,
    request_id uuid not null,
    first_name text not null,
    last_name text not null,
    email text not null,
    sender_first_name text not null,
    from_address text,
    lease uuid,
    lease_until timestamptz,
    first_dispatch timestamptz,
    provider_id text,
    unique(issuer, request_id)
);

-- A second device can open the same addressed invitation with its own
-- operation ID. Remember that alias across expiry and redemption too.
create table tw_private.parent_invitation_email_operations (
    issuer uuid not null references tw_private.members on delete cascade,
    request_id uuid not null,
    invite_id uuid not null references tw_private.parent_invitation_emails on delete cascade,
    primary key (issuer, request_id)
);

create function tw_private.parent_invitation_code(family uuid, issuer uuid, request uuid)
returns text language sql stable set search_path = '' as $$
    select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789',
        1 + get_byte(tw_private.code_digest('parent-invite:' || family || ':' || issuer || ':' || request), idx) % 32, 1),
        '' order by idx) from generate_series(0, 11) idx
$$;

create function tw_private.prepare_addressed_parent_invite(family uuid, actor uuid, request uuid, retire_others boolean)
returns tw_private.invites language plpgsql set search_path = '' as $$
declare
    i tw_private.invites;
    issued text;
    join_code text := tw_private.parent_invitation_code(family, actor, request);
begin
    if request is null then raise exception 'An invitation request is required'; end if;
    select * into i from tw_private.invites where digest = tw_private.code_digest(join_code);
    if found then
        if i.family_id <> family or i.issuer <> actor or i.role <> 'parent' or i.status <> 'open' or i.expires_at <= now() then
            raise exception 'This invitation was claimed, replaced or expired. Check Family for requests.';
        end if;
    else
        issued := public.issue_invite(family, 'parent');
        update tw_private.invites set digest = tw_private.code_digest(join_code)
            where digest = tw_private.code_digest(issued) and issuer = actor returning * into strict i;
        if retire_others then
            update tw_private.invites set status = 'cancelled' where family_id = family and issuer = actor
                and role = 'parent' and status = 'open' and id <> i.id;
        end if;
    end if;
    return i;
end $$;

-- Existing clients explicitly replace prior open invitations. New email
-- delivery and legacy clients use the same code derivation and seat checks.
create or replace function public.prepare_parent_invitation(p_family_id uuid, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f tw_private.families; actor tw_private.members; i tw_private.invites;
begin
    select * into strict f from tw_private.families where id = p_family_id for update;
    actor := tw_private.parent(p_family_id);
    if f.parent_departed or (select count(*) from tw_private.members where family_id = f.id
        and role = 'parent' and ended_at is null) >= 2 then
        raise exception 'A co-parent invitation is unavailable for this family';
    end if;
    i := tw_private.prepare_addressed_parent_invite(f.id, actor.id, p_request_id, true);
    return jsonb_build_object('id', i.id, 'expires_at', i.expires_at, 'code', tw_private.parent_invitation_code(f.id, actor.id, p_request_id));
end $$;

create function tw_private.parent_email_receipt(i tw_private.invites, e tw_private.parent_invitation_emails)
returns jsonb language sql stable set search_path = '' as $$
    select jsonb_build_object('id', i.id, 'request_id', e.request_id, 'expires_at', i.expires_at,
        'code', tw_private.parent_invitation_code(i.family_id, i.issuer, e.request_id),
        'first_name', e.first_name, 'last_name', e.last_name, 'email', e.email,
        'status', case
            when i.status = 'approved' then 'joined'
            when i.status in ('declined', 'cancelled') then 'cancelled'
            when i.expires_at <= now() then 'expired'
            when i.status = 'pending' then 'claimed'
            when e.provider_id is not null then 'sent'
            else 'unsent' end)
$$;

create function public.parent_invitation_email_status(p_family_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare actor tw_private.members := tw_private.parent(p_family_id);
begin
    return (select tw_private.parent_email_receipt(i, e)
        from tw_private.parent_invitation_emails e join tw_private.invites i on i.id = e.invite_id
        where e.issuer = actor.id and (e.provider_id is not null or i.status in ('pending', 'approved'))
        order by (i.status = 'approved' and exists(select 1 from tw_private.members
            where family_id = i.family_id and user_id = i.claimed_by and ended_at is null)) desc,
            i.created_at desc, i.id limit 1);
end $$;

-- Called under the parent's own JWT. Bind the request to the family, issuer,
-- names and address before the service can attempt delivery.
create function public.prepare_parent_invitation_email(p_family_id uuid, p_request_id uuid,
    p_first_name text, p_last_name text, p_email text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    actor tw_private.members;
    family tw_private.families;
    i tw_private.invites;
    e tw_private.parent_invitation_emails;
    given text;
begin
    select * into strict family from tw_private.families where id = p_family_id for update;
    actor := tw_private.parent(p_family_id);
    if p_request_id is null or p_first_name is null or length(trim(p_first_name)) < 1 or
        p_last_name is null or length(trim(p_last_name)) < 1 or length(trim(p_first_name) || ' ' || trim(p_last_name)) > 100
        or concat(p_first_name, p_last_name) ~ '[[:cntrl:]]' or p_email is null
        or octet_length(p_email) > 254 or p_email !~ '^[^@[:space:][:cntrl:]]+@[^@[:space:][:cntrl:]]+[.][^@[:space:][:cntrl:]]+$'
    then raise exception 'Invalid invitation contact'; end if;
    select existing.* into e from tw_private.parent_invitation_email_operations op
        join tw_private.parent_invitation_emails existing on existing.invite_id = op.invite_id
        where op.issuer = actor.id and op.request_id = p_request_id for update of existing;
    if not found then
        select existing.* into e from tw_private.parent_invitation_emails existing
            join tw_private.invites open_invite on open_invite.id = existing.invite_id
            where existing.issuer = actor.id and existing.email = p_email and existing.first_name = trim(p_first_name)
                and existing.last_name = trim(p_last_name) and open_invite.status = 'open' and open_invite.expires_at > now()
            order by open_invite.created_at desc limit 1 for update of existing;
    end if;
    if found then
        if (e.email, e.first_name, e.last_name) is distinct from (p_email, trim(p_first_name), trim(p_last_name)) then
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
        given := coalesce(nullif(trim(actor.first_name), ''), (regexp_split_to_array(trim(actor.display_name), '[[:space:]]+'))[1]);
        if given is null or lower(given) in ('', 'you', 'me') or given ~ '[[:cntrl:]]' then
            raise exception 'Add your first name in Family before sending.';
        end if;
        i := tw_private.prepare_addressed_parent_invite(family.id, actor.id, p_request_id, false);
        insert into tw_private.parent_invitation_emails(invite_id, issuer, request_id, first_name, last_name, email, sender_first_name)
        values (i.id, actor.id, p_request_id, trim(p_first_name), trim(p_last_name), p_email, given) returning * into e;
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

-- Only the Edge Function may acquire a send lease and record provider acceptance.
create function public.start_parent_invitation_delivery(p_id uuid, p_user uuid, p_from text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f tw_private.families; i tw_private.invites; e tw_private.parent_invitation_emails; uncertain boolean;
begin
    select * into strict f from tw_private.families where id = (select family_id from tw_private.invites where id = p_id) for update;
    select * into strict e from tw_private.parent_invitation_emails where invite_id = p_id for update;
    select * into strict i from tw_private.invites where id = p_id;
    if not exists(select 1 from tw_private.members where id = i.issuer and user_id = p_user and role = 'parent' and ended_at is null)
        then raise exception 'Parent permission required' using errcode = '42501'; end if;
    if e.provider_id is not null then return jsonb_build_object('sent', true); end if;
    if f.parent_departed or (select count(*) from tw_private.members where family_id = f.id and role = 'parent' and ended_at is null) >= 2 then
        raise exception 'A co-parent invitation is unavailable for this family';
    end if;
    if e.lease_until > now() then return jsonb_build_object('busy', true); end if;
    if i.status <> 'open' or i.expires_at <= now() or e.first_dispatch <= now() - interval '23 hours 59 minutes'
        then raise exception 'Invitation is no longer eligible for delivery'; end if;
    uncertain := e.first_dispatch is not null;
    update tw_private.parent_invitation_emails set lease = gen_random_uuid(), lease_until = now() + interval '45 seconds',
        first_dispatch = coalesce(first_dispatch, now()), from_address = coalesce(from_address, p_from)
        where invite_id = p_id returning * into e;
    return jsonb_build_object('lease', e.lease, 'from', e.from_address, 'sender', e.sender_first_name, 'uncertain', uncertain);
end $$;

create function public.finish_parent_invitation_delivery(p_id uuid, p_lease uuid, p_provider_id text, p_definite_failure boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
    update tw_private.parent_invitation_emails set lease = null, lease_until = null, provider_id = p_provider_id,
        from_address = case when p_definite_failure and p_provider_id is null then null else from_address end,
        first_dispatch = case when p_definite_failure and p_provider_id is null then null else first_dispatch end
        where invite_id = p_id and lease = p_lease and provider_id is null;
    if not found then raise exception 'Delivery already being reconciled'; end if;
end $$;

revoke all on function public.prepare_parent_invitation_email(uuid,uuid,text,text,text), public.parent_invitation_email_status(uuid),
    public.start_parent_invitation_delivery(uuid,uuid,text), public.finish_parent_invitation_delivery(uuid,uuid,text,boolean)
    from public, anon, authenticated;
grant execute on function public.prepare_parent_invitation_email(uuid,uuid,text,text,text), public.parent_invitation_email_status(uuid) to authenticated;
grant execute on function public.start_parent_invitation_delivery(uuid,uuid,text), public.finish_parent_invitation_delivery(uuid,uuid,text,boolean) to service_role;
