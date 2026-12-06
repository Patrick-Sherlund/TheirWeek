-- Return the recorded membership with an accepted contact, including on receipt refresh.
create or replace function tw_private.parent_email_receipt(i tw_private.invites, e tw_private.parent_invitation_emails)
returns jsonb language sql stable set search_path = '' as $$
    select jsonb_build_object('id', i.id, 'request_id', e.request_id, 'expires_at', i.expires_at,
        'code', tw_private.parent_invitation_code(i.family_id, i.issuer, e.request_id),
        'first_name', e.first_name, 'last_name', e.last_name, 'email', e.email,
        'accepted_member_id', case when i.status = 'approved' then e.accepted_member_id end,
        'status', case
            when i.status = 'approved' then 'joined'
            when i.status in ('declined', 'cancelled') then 'cancelled'
            when i.expires_at <= now() then 'expired'
            when i.status = 'pending' then 'needs_verification'
            when e.provider_id is not null then 'sent'
            else 'unsent' end)
$$;

-- A contributed story can be published later than the original submission.
alter table tw_private.records add column published_at timestamptz;

create function tw_private.record_story_publication() returns trigger
language plpgsql set search_path = '' as $$
begin
    if tg_op = 'INSERT' then
        new.published_at := new.created_at;
    elsif old.payload->>'status' is distinct from 'published' then
        new.published_at := statement_timestamp();
    end if;
    return new;
end $$;
revoke all on function tw_private.record_story_publication() from public, anon, authenticated;
create trigger record_story_publication before insert or update of payload on tw_private.records
for each row when (new.kind = 'story' and new.payload->>'status' = 'published')
execute function tw_private.record_story_publication();

-- Resolve update authors through the original membership, even after departure.
create or replace function tw_private.record_json(r tw_private.records,m tw_private.members) returns jsonb language sql stable set search_path='' as $$
    select jsonb_build_object('id',r.id,'family_id',r.family_id,'author',r.author,'kind',r.kind,'payload',r.payload,
        'revision',r.revision,'created_at',r.created_at,'recipients',case when m.role='parent' then
            (select coalesce(jsonb_agg(v.user_id order by v.user_id),'[]') from tw_private.members v where v.id=any(r.recipients) and v.ended_at is null)
            else '[]'::jsonb end)
        || coalesce((select jsonb_build_object('author_display_name', a.display_name)
                || case when m.role = 'parent' then jsonb_build_object('author_membership_id', a.id) else '{}'::jsonb end
            from tw_private.members a where r.kind in ('meal','school','story')
                and a.id = r.author_membership and a.family_id = r.family_id and a.user_id = r.author), '{}'::jsonb)
        || case when r.published_at is not null then jsonb_build_object('published_at', r.published_at) else '{}'::jsonb end
        || coalesce((select jsonb_build_object('variants',a.variants) from tw_private.assets a
            where a.record_id=r.id and a.family_id=r.family_id and a.state='attached'),'{}'::jsonb)
$$;
