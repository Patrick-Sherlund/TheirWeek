-- An upgraded phone can already hold an approved, ungrouped invitation batch.
-- Notify its parents once when recovery attaches the historical review scope.
create function tw_private.refresh_legacy_initial_reviews() returns trigger
language plpgsql set search_path = '' as $$
begin
    insert into public.family_invalidations(recipient_id)
    select distinct m.user_id
    from newly_tagged n join prior_tags p using (record_id)
    join tw_private.records r on r.id=n.record_id
    join tw_private.members m on m.family_id=r.family_id and m.role='parent' and m.ended_at is null
    where p.initial_review_id is null and n.initial_review_id is not null and r.payload->>'status'='approved';
    return null;
end $$;
create trigger refresh_legacy_initial_reviews after update on tw_private.custody_setup_items
    referencing old table as prior_tags new table as newly_tagged
    for each statement execute function tw_private.refresh_legacy_initial_reviews();
revoke all on function tw_private.refresh_legacy_initial_reviews() from public, anon, authenticated;

-- put_record emits a notification for each approved child. The group decision
-- has one recipient and any member record opens that same review on the phone.
create function tw_private.notify_initial_rotation_once() returns trigger
language plpgsql set search_path = '' as $$
begin
    if exists (
        select 1 from tw_private.custody_setup_items i
        join tw_private.initial_rotation_reviews g on g.id=i.initial_review_id and g.family_id=new.family_id
        join tw_private.records r on r.id=i.record_id
        where i.record_id=new.record_id and g.accepted_revisions is not null
          and r.author=new.recipient and r.payload->>'status'='approved'
          and exists (select 1 from tw_private.custody_setup_items sibling
                      where sibling.initial_review_id=g.id and sibling.record_id<i.record_id)
    ) then return null; end if;
    return new;
end $$;
create trigger notify_initial_rotation_once before insert on tw_private.outbox
    for each row execute function tw_private.notify_initial_rotation_once();
revoke all on function tw_private.notify_initial_rotation_once() from public, anon, authenticated;
