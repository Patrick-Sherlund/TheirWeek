-- New invitation deliveries use named participants. Preserve the template of
-- any delivery whose original provider request may already have succeeded.
alter table tw_private.parent_invitation_emails
    drop constraint parent_invitation_emails_template_version_check,
    add check (template_version in (1, 2, 3)),
    alter column template_version set default 3;
update tw_private.parent_invitation_emails set template_version = 3
where first_dispatch is null and provider_id is null;

-- Interpret old viewer-relative name fields the same way as FamilyMember.recordedName.
create function tw_private.recorded_person_name(name text) returns text
language sql immutable strict set search_path = '' as $$
    select case when lower((regexp_split_to_array(trim(name), '[[:space:]]+'))[1]) not in ('', 'you', 'me')
                then nullif(trim(name), '') end
$$;
revoke all on function tw_private.recorded_person_name(text) from public, anon, authenticated;

create or replace function public.prepare_parent_invitation_email(p_family_id uuid, p_request_id uuid,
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
        given := coalesce(tw_private.recorded_person_name(actor.first_name),
                          (regexp_split_to_array(tw_private.recorded_person_name(actor.display_name), '[[:space:]]+'))[1]);
        if given is null or given ~ '[[:cntrl:]]' then
            raise exception 'Add a first name in Family before sending.';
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

create or replace function public.google_start(p_family_id uuid,p_state_hash text) returns void language plpgsql security definer set search_path='' as $$
declare m tw_private.members;
begin
 perform 1 from tw_private.families where id=p_family_id for update;
 m:=tw_private.parent(p_family_id);
 if length(p_state_hash)<>64 then raise exception 'Invalid consent state'; end if;
 if exists(select 1 from tw_private.writers where family_id=p_family_id and user_id=m.user_id and transport='google-eventkit' and expires_at>now()) then raise exception 'Disconnect the Google calendar on the iPhone first'; end if;
 insert into tw_private.google_links as l(family_id,user_id,state_hash,state_until) values(p_family_id,m.user_id,p_state_hash,now()+interval '10 minutes') on conflict(family_id,user_id) do update set state_hash=excluded.state_hash,state_until=excluded.state_until,state='authorizing',generation=l.generation+1 where l.state in ('authorizing','reconnect');
 if not found then raise exception 'Google already connected or awaiting recovery'; end if;
end $$;

-- Store the byline separately so backfilling it does not edit family records,
-- enqueue notifications, or change their revisions.
create table tw_private.update_author_names (
    record_id uuid primary key references tw_private.records(id) on delete cascade,
    display_name text not null
);
revoke all on tw_private.update_author_names from public, anon, authenticated;

create function tw_private.capture_update_author() returns trigger
language plpgsql set search_path = '' as $$
begin
    insert into tw_private.update_author_names(record_id, display_name)
        select new.id, coalesce(tw_private.recorded_person_name(m.display_name),
                                tw_private.recorded_person_name(m.first_name), initcap(m.role))
        from tw_private.members m
        where m.id = new.author_membership and m.user_id = new.author and m.family_id = new.family_id;
    return new;
end $$;
revoke all on function tw_private.capture_update_author() from public, anon, authenticated;
create trigger capture_update_author after insert on tw_private.records
for each row when (new.kind in ('meal','school','story')) execute function tw_private.capture_update_author();

insert into tw_private.update_author_names(record_id, display_name)
select r.id, coalesce(tw_private.recorded_person_name(m.display_name),
                      tw_private.recorded_person_name(m.first_name), initcap(m.role))
from tw_private.records r join tw_private.members m
    on m.id = r.author_membership and m.user_id = r.author and m.family_id = r.family_id
where r.kind in ('meal','school','story') on conflict (record_id) do nothing;

create or replace function tw_private.record_json(r tw_private.records,m tw_private.members) returns jsonb language sql stable set search_path='' as $$
    select jsonb_build_object('id',r.id,'family_id',r.family_id,'author',r.author,'kind',r.kind,'payload',r.payload,
        'revision',r.revision,'created_at',r.created_at,'recipients',case when m.role='parent' then
            (select coalesce(jsonb_agg(v.user_id order by v.user_id),'[]') from tw_private.members v where v.id=any(r.recipients) and v.ended_at is null)
            else '[]'::jsonb end)
        || coalesce((select jsonb_build_object('author_display_name', n.display_name)
                || case when m.role = 'parent' then jsonb_build_object('author_membership_id', a.id) else '{}'::jsonb end
            from tw_private.members a join tw_private.update_author_names n on n.record_id = r.id where r.kind in ('meal','school','story')
                and a.id = r.author_membership and a.family_id = r.family_id and a.user_id = r.author), '{}'::jsonb)
        || case when r.published_at is not null then jsonb_build_object('published_at', r.published_at) else '{}'::jsonb end
        || coalesce((select jsonb_build_object('variants',a.variants) from tw_private.assets a
            where a.record_id=r.id and a.family_id=r.family_id and a.state='attached'),'{}'::jsonb)
$$;
