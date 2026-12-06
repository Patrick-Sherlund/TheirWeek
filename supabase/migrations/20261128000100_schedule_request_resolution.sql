-- Existing requests recorded submission and creation. Leave earlier decisions undated.
alter table tw_private.records add column resolved_at timestamptz;

-- A decision changes status in the existing approval transaction. This also captures
-- withdrawals performed by close_departed_swaps when a parent leaves the family.
create function tw_private.record_request_resolution() returns trigger
language plpgsql set search_path = '' as $$
begin
    new.resolved_at := statement_timestamp();
    return new;
end $$;
revoke all on function tw_private.record_request_resolution() from public, anon, authenticated;
create trigger record_request_resolution before update of payload on tw_private.records
for each row when (old.kind = 'proposal' and old.payload->>'status' = 'pending'
                   and new.payload->>'status' in ('approved', 'declined', 'withdrawn'))
execute function tw_private.record_request_resolution();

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
        || case when r.resolved_at is not null then jsonb_build_object('resolved_at', r.resolved_at) else '{}'::jsonb end
        || coalesce((select jsonb_build_object('variants',a.variants) from tw_private.assets a
            where a.record_id=r.id and a.family_id=r.family_id and a.state='attached'),'{}'::jsonb)
$$;
