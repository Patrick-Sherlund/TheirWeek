-- The delivery record is the distinction between an addressed co-parent invitation
-- and an ordinary request to join. A role or a deep-link parameter cannot make it direct.
alter table tw_private.parent_invitation_emails
    add column accepted_member_id uuid references tw_private.members(id) on delete set null,
    add column template_version smallint not null default 1 check (template_version in (1, 2));
alter table tw_private.parent_invitation_emails alter column template_version set default 2;
update tw_private.parent_invitation_emails set template_version = 2
    where first_dispatch is null and provider_id is null;

-- Recover the membership of an already approved invitation without creating access.
update tw_private.parent_invitation_emails e set accepted_member_id = m.id
from tw_private.invites i join tw_private.members m
    on m.family_id = i.family_id and m.user_id = i.claimed_by and m.role = 'parent'
    and m.joined_at >= i.created_at and m.joined_at < i.expires_at and m.ended_at is null
where e.invite_id = i.id and i.status = 'approved'
    and not exists(select 1 from tw_private.members previous where previous.id <> m.id
        and previous.family_id = m.family_id and previous.user_id = m.user_id and previous.role = 'parent'
        and previous.joined_at >= i.created_at and previous.joined_at <= m.joined_at)
    and exists(select 1 from auth.users u where u.id = m.user_id and u.email_confirmed_at is not null
        and lower(trim(u.email)) = lower(trim(e.email)));

-- Preserve the original Resend payload across an uncertain send and its retry.
alter function public.start_parent_invitation_delivery(uuid,uuid,text) set schema tw_private;
revoke all on function tw_private.start_parent_invitation_delivery(uuid,uuid,text) from public, anon, authenticated, service_role;
create function public.start_parent_invitation_delivery(p_id uuid, p_user uuid, p_from text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare delivery jsonb;
begin
    delivery := tw_private.start_parent_invitation_delivery(p_id, p_user, p_from);
    return delivery || jsonb_build_object('template_version',
        (select e.template_version from tw_private.parent_invitation_emails e where e.invite_id = p_id));
end $$;
revoke all on function public.start_parent_invitation_delivery(uuid,uuid,text) from public, anon, authenticated;
grant execute on function public.start_parent_invitation_delivery(uuid,uuid,text) to service_role;

create function tw_private.active_invitation_membership(i tw_private.invites, e tw_private.parent_invitation_emails, caller uuid)
returns uuid language sql stable set search_path = '' as $$
    select m.id from tw_private.members m where i.status = 'approved' and i.claimed_by = caller
        and m.id = e.accepted_member_id and m.user_id = caller and m.family_id = i.family_id
        and m.role = 'parent' and m.ended_at is null
$$;

create function tw_private.can_join_addressed_family(i tw_private.invites, e tw_private.parent_invitation_emails,
    f tw_private.families, caller uuid)
returns boolean language sql stable set search_path = '' as $$
    select i.role = 'parent' and e.issuer = i.issuer and nullif(trim(e.provider_id), '') is not null
        and (i.status = 'open' or (i.status = 'pending' and i.claimed_by = caller))
        and i.expires_at > statement_timestamp() and not f.parent_departed
        and exists (select 1 from auth.users u where u.id = caller and u.email_confirmed_at is not null
            and lower(trim(u.email)) = lower(trim(e.email)))
        and not exists (select 1 from auth.users u where u.id <> caller and u.email_confirmed_at is not null
            and lower(trim(u.email)) = lower(trim(e.email)))
        and not exists (select 1 from tw_private.deletion_jobs where user_id = caller)
        and exists (select 1 from tw_private.members where id = i.issuer and family_id = f.id
            and role = 'parent' and ended_at is null)
        and not exists (select 1 from tw_private.members where family_id = f.id and user_id = caller and ended_at is null)
        and (select count(*) from tw_private.members where family_id = f.id and role = 'parent' and ended_at is null) < 2
$$;

create function tw_private.invitation_attempt(caller uuid) returns boolean language sql volatile set search_path = '' as $$
    insert into tw_private.redeem_attempts as a values(caller,now(),1) on conflict(user_id) do update
        set since=case when a.since < now()-interval '1 hour' then now() else a.since end,
            attempts=case when a.since < now()-interval '1 hour' then 1 else a.attempts+1 end
        returning attempts <= 20
$$;

-- Opening a link discloses the destination only to the intended recipient.
-- Failed lookups share redemption's existing rate limit. No preview writes an invitation or membership.
create function public.preview_family_invitation(p_code text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    caller uuid := tw_private.actor();
    i tw_private.invites;
    e tw_private.parent_invitation_emails;
    f tw_private.families;
begin
    select * into i from tw_private.invites where digest = tw_private.code_digest(p_code);
    select * into e from tw_private.parent_invitation_emails where invite_id = i.id;
    if e.invite_id is not null and tw_private.active_invitation_membership(i,e,caller) is not null then
        return jsonb_build_object('kind','direct','family_id',i.family_id,'family_name',
            (select name from tw_private.families where id = i.family_id));
    end if;
    if exists (select 1 from tw_private.redeem_attempts where user_id = caller and since >= now()-interval '1 hour' and attempts >= 20)
        then return null; end if;
    if e.invite_id is not null then
        select * into f from tw_private.families where id = i.family_id;
        if tw_private.can_join_addressed_family(i,e,f,caller) then
            return jsonb_build_object('kind','direct','family_id',f.id,'family_name',f.name);
        end if;
    elsif i.expires_at > now() and (i.status = 'open' or (i.status = 'pending' and i.claimed_by = caller))
        and exists(select 1 from tw_private.members where id = i.issuer and ended_at is null) then
        return jsonb_build_object('kind','request');
    end if;
    perform tw_private.invitation_attempt(caller);
    return null;
end $$;
revoke all on function public.preview_family_invitation(text) from public,anon,authenticated;
grant execute on function public.preview_family_invitation(text) to authenticated;

-- Both callers hold the family and invitation locks in that order. The member insert
-- also queues the existing family invalidations for both parents in this transaction.
create function tw_private.accept_addressed_parent(i tw_private.invites, e tw_private.parent_invitation_emails,
    f tw_private.families, caller uuid, display text, given text)
returns jsonb language plpgsql set search_path = '' as $$
declare member_id uuid;
begin
    perform 1 from auth.users where id = caller for share;
    if not coalesce(tw_private.can_join_addressed_family(i,e,f,caller), false)
        or i.expires_at <= clock_timestamp() then return null; end if;
    display := coalesce(nullif(trim(display), ''), concat_ws(' ', e.first_name, e.last_name));
    given := coalesce(nullif(trim(given), ''), (regexp_split_to_array(display, '[[:space:]]+'))[1]);
    if length(display) not between 1 and 100 or length(given) not between 1 and 100 then return null; end if;
    insert into tw_private.members(family_id,user_id,role,display_name,first_name)
        values (f.id,caller,'parent',display,given) returning id into member_id;
    update tw_private.invites set claimed_by = caller, display_name = display, first_name = given,
        phrase = null, status = 'approved' where id = i.id returning * into i;
    update tw_private.parent_invitation_emails set accepted_member_id = member_id where invite_id = i.id;
    return tw_private.request_json(i) || jsonb_build_object('family_id',f.id,'member_id',member_id);
end $$;

-- Keep the original matching-phrase command behind the dispatcher so both legacy
-- client signatures still follow the invite's server-recorded kind.
alter function public.claim_invite(text,text) set schema tw_private;
revoke all on function tw_private.claim_invite(text,text) from public,anon,authenticated;
create function tw_private.claim_family_invitation(p_code text, display text, given text)
returns jsonb language plpgsql set search_path = '' as $$
declare
    caller uuid := tw_private.actor();
    i tw_private.invites;
    e tw_private.parent_invitation_emails;
    f tw_private.families;
    member_id uuid;
    claim jsonb;
begin
    select * into f from tw_private.families where id = (
        select family_id from tw_private.invites where digest = tw_private.code_digest(p_code)) for update;
    select * into i from tw_private.invites where family_id = f.id and digest = tw_private.code_digest(p_code) for update;
    select * into e from tw_private.parent_invitation_emails where invite_id = i.id;
    if i.id is null then perform tw_private.invitation_attempt(caller); return null; end if;
    if e.invite_id is null then
        claim := tw_private.claim_invite(p_code,display);
        update tw_private.invites set first_name = given
            where id = (claim->>'id')::uuid and claimed_by = caller and given is not null
            and status = 'pending' and display_name = display and first_name is null;
        return claim;
    end if;
    member_id := tw_private.active_invitation_membership(i,e,caller);
    if member_id is not null then
        return tw_private.request_json(i) || jsonb_build_object('family_id',f.id,'member_id',member_id);
    end if;
    if not tw_private.invitation_attempt(caller) then return null; end if;
    return tw_private.accept_addressed_parent(i,e,f,caller,display,given);
end $$;

create function public.claim_invite(p_code text,p_display_name text)
returns jsonb language sql security definer set search_path = '' as $$
    select tw_private.claim_family_invitation(p_code,p_display_name,null)
$$;
revoke all on function public.claim_invite(text,text) from public,anon,authenticated;
grant execute on function public.claim_invite(text,text) to authenticated;
create or replace function public.claim_invite(p_code text, p_first_name text, p_last_name text)
returns jsonb language sql security definer set search_path = '' as $$
    select tw_private.claim_family_invitation(p_code,
        case when nullif(trim(p_first_name),'') is not null then concat_ws(' ',trim(p_first_name),nullif(trim(p_last_name),'')) end,
        nullif(trim(p_first_name),''))
$$;

-- The two approval inboxes contain only requests that need a decision.
create or replace function public.list_invites(p_family_id uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    perform tw_private.parent(p_family_id);
    return (select coalesce(jsonb_agg(tw_private.request_json(i) order by i.created_at desc),'[]')
        from tw_private.invites i where family_id=p_family_id and status in ('open','pending') and expires_at>now()
        and not exists(select 1 from tw_private.parent_invitation_emails e where e.invite_id = i.id));
end $$;
create or replace function public.list_my_requests() returns jsonb language sql stable security definer set search_path = '' as $$
    select coalesce(jsonb_agg(tw_private.request_json(i) order by i.created_at desc),'[]') from tw_private.invites i
        where claimed_by = tw_private.actor()
          and not exists(select 1 from tw_private.parent_invitation_emails e where e.invite_id = i.id)
$$;

alter function public.decide_invite(uuid,boolean) set schema tw_private;
revoke all on function tw_private.decide_invite(uuid,boolean) from public,anon,authenticated;
create function public.decide_invite(p_id uuid,p_approve boolean) returns void language plpgsql security definer set search_path = '' as $$
declare family uuid;
begin
    select f.id into strict family from tw_private.families f join tw_private.invites i on i.family_id = f.id
        where i.id = p_id for update of f;
    perform tw_private.parent(family);
    if p_approve and exists(select 1 from tw_private.parent_invitation_emails where invite_id = p_id) then
        raise exception 'The invited co-parent joins using their invitation.' using errcode = '42501';
    end if;
    perform tw_private.decide_invite(p_id,p_approve);
end $$;
revoke all on function public.decide_invite(uuid,boolean) from public,anon,authenticated;
grant execute on function public.decide_invite(uuid,boolean) to authenticated;

-- A legacy pending claim and its server-issued phrase are written only by an explicit
-- authenticated claim. Require the confirmed address and the last Auth user update
-- to predate the invitation. The current address alone cannot prove which address
-- belonged to that account when it claimed. Also require a delivered invitation,
-- a single candidate for the seat and all of today's seat/validity checks.
-- A contact name, mail dispatch or unopened link is never evidence of a claim.
do $$
declare candidate record; f tw_private.families; i tw_private.invites; e tw_private.parent_invitation_emails;
begin
    for candidate in select old.family_id, old.id from tw_private.invites old join tw_private.parent_invitation_emails email
        on email.invite_id = old.id where old.status = 'pending' order by old.family_id, old.id loop
        select * into f from tw_private.families where id = candidate.family_id for update;
        select * into i from tw_private.invites where id = candidate.id for update;
        select * into e from tw_private.parent_invitation_emails where invite_id = i.id;
        perform 1 from auth.users where id = i.claimed_by for share;
        if i.status <> 'pending' or i.claimed_by is null or coalesce(i.phrase, '') !~ '^[0-9A-F]{8}$'
            or nullif(trim(i.display_name),'') is null or e.first_dispatch is null
            or not exists(select 1 from auth.users u where u.id = i.claimed_by
                and u.updated_at <= i.created_at and u.email_confirmed_at <= i.created_at
                and lower(trim(u.email)) = lower(trim(e.email)))
            or exists(select 1 from tw_private.invites other join tw_private.parent_invitation_emails addressed on addressed.invite_id = other.id
                where other.family_id = f.id and other.id <> i.id and other.status = 'pending' and other.expires_at > now())
            then continue; end if;
        perform tw_private.accept_addressed_parent(i,e,f,i.claimed_by,i.display_name,i.first_name);
    end loop;
end $$;

-- Remaining historical claims are explicitly flagged. An issuer can retire the invite.
-- Only the intended recipient can complete it via a fresh, verified Join family tap.
create or replace function tw_private.parent_email_receipt(i tw_private.invites, e tw_private.parent_invitation_emails)
returns jsonb language sql stable set search_path = '' as $$
    select jsonb_build_object('id', i.id, 'request_id', e.request_id, 'expires_at', i.expires_at,
        'code', tw_private.parent_invitation_code(i.family_id, i.issuer, e.request_id),
        'first_name', e.first_name, 'last_name', e.last_name, 'email', e.email,
        'status', case
            when i.status = 'approved' then 'joined'
            when i.status in ('declined', 'cancelled') then 'cancelled'
            when i.expires_at <= now() then 'expired'
            when i.status = 'pending' then 'needs_verification'
            when e.provider_id is not null then 'sent'
            else 'unsent' end)
$$;

revoke all on function tw_private.active_invitation_membership(tw_private.invites,tw_private.parent_invitation_emails,uuid),
    tw_private.can_join_addressed_family(tw_private.invites,tw_private.parent_invitation_emails,tw_private.families,uuid),
    tw_private.invitation_attempt(uuid),
    tw_private.accept_addressed_parent(tw_private.invites,tw_private.parent_invitation_emails,tw_private.families,uuid,text,text),
    tw_private.claim_family_invitation(text,text,text)
    from public, anon, authenticated;
