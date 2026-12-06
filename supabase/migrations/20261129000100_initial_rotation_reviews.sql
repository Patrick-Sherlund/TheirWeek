-- A review adds consent scope to existing per-child cycle records. The ordinary
-- custody engine still consumes those records, their original dates and caregivers.
create table tw_private.initial_rotation_reviews (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references tw_private.families on delete cascade,
    recipient_member uuid not null references tw_private.members on delete cascade,
    accepted_revisions jsonb
);
alter table tw_private.initial_rotation_reviews enable row level security;
revoke all on tw_private.initial_rotation_reviews from public, anon, authenticated;
alter table tw_private.custody_setup_items add column initial_review_id uuid
    references tw_private.initial_rotation_reviews on delete set null;
create index custody_initial_review_items on tw_private.custody_setup_items(initial_review_id)
    where initial_review_id is not null;

-- Keep the family schedule writer, client compatibility and audit fields in one place.
alter function tw_private.record_json(tw_private.records,tw_private.members) rename to record_json_without_initial_review;
create function tw_private.record_json(r tw_private.records, m tw_private.members)
returns jsonb language sql stable set search_path = '' as $$
    select tw_private.record_json_without_initial_review(r,m) || coalesce((
        select jsonb_build_object('initial_rotation_review_id',i.initial_review_id)
        from tw_private.custody_setup_items i where r.kind='proposal' and i.record_id=r.id and i.initial_review_id is not null
    ), '{}'::jsonb)
$$;

-- The group is frozen when offered. Group by the actual cycle (including
-- caregiver IDs, time zone, pickup and phase), and only for Same schedule.
-- Previously reviewed children are never silently added to an outstanding review.
create function tw_private.group_initial_rotation_batch(batch uuid, sender tw_private.members, recipient tw_private.members)
returns void language plpgsql set search_path = '' as $$
declare
    child_group record;
    review uuid;
begin
    for child_group in
        select array_agg(r.id order by r.id) as ids
        from tw_private.custody_setup_items i join tw_private.records r on r.id=i.record_id
        where i.batch_id=batch and i.initial_review_id is null and r.family_id=sender.family_id
          and r.author_membership=sender.id and r.kind='proposal' and r.payload->>'type'='cycle'
          and r.payload->>'proposer'=sender.user_id::text
          and r.payload->>'status' in ('pending','approved')
          and (r.payload->>'cycle')::jsonb->>'parentA'=sender.user_id::text
          and (r.payload->>'cycle')::jsonb->>'parentB'=recipient.user_id::text
        group by r.payload->>'status', (r.payload->>'cycle')::jsonb,
                 case when r.payload->>'custodySetupMode'='same' then null else r.id end
    loop
        insert into tw_private.initial_rotation_reviews(family_id,recipient_member)
            values(sender.family_id,recipient.id) returning id into review;
        update tw_private.custody_setup_items set initial_review_id=review where record_id=any(child_group.ids);
    end loop;
end $$;

-- This trigger sorts after propose_invited_calendar. That trigger exclusively
-- uses the plans frozen when the invitation was sent, rather than later edits.
create function tw_private.review_invited_calendar() returns trigger language plpgsql set search_path = '' as $$
declare sender tw_private.members; recipient tw_private.members;
begin
    select * into strict sender from tw_private.members where id=new.issuer;
    select * into strict recipient from tw_private.members where id=new.accepted_member_id;
    perform tw_private.group_initial_rotation_batch(new.invite_id, sender, recipient);
    return null;
end $$;
create trigger review_invited_calendar after update of accepted_member_id on tw_private.parent_invitation_emails
    for each row when (new.share_setup_calendar and old.accepted_member_id is null and new.accepted_member_id is not null)
    execute function tw_private.review_invited_calendar();

-- Recover at a family entry point, not from a visible day or calendar month.
-- For older addressed invitations respect the frozen consent scope even if
-- children or the organizer's private plan changed after sending.
create function public.ensure_initial_rotation_reviews(p_family_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    f tw_private.families;
    caller tw_private.members;
    sender tw_private.members;
    recipient tw_private.members;
    invitation record;
    saved tw_private.organizer_calendar_plans;
    cycle jsonb;
    proposal jsonb;
    proposed uuid;
    prior_ids uuid[];
    had_invitation boolean := false;
begin
    select * into strict f from tw_private.families where id=p_family_id for update;
    caller := tw_private.parent(f.id);
    select m.* into sender from tw_private.members m join tw_private.onboarding_family_operations op
        on op.member_id=m.id and op.user_id=m.user_id
        where m.family_id=f.id and m.role='parent' and m.ended_at is null;
    select m.* into recipient from tw_private.members m
        where m.family_id=f.id and m.id<>sender.id and m.role='parent' and m.ended_at is null;
    if f.parent_departed or sender.id is null or recipient.id is null then return '[]'; end if;
    for invitation in select e.invite_id, e.share_setup_calendar from tw_private.parent_invitation_emails e
        where e.issuer=sender.id and e.accepted_member_id=recipient.id
    loop
        had_invitation := true;
        if invitation.share_setup_calendar then
            perform tw_private.group_initial_rotation_batch(invitation.invite_id,sender,recipient);
        end if;
    end loop;

    if not had_invitation then
        for saved in select p.* from tw_private.organizer_calendar_plans p
            where p.organizer_member=sender.id order by p.child_id
        loop
            cycle := jsonb_set(saved.plan->'cycle','{parentB}',to_jsonb(recipient.user_id::text));
            if cycle->>'handlingParentID'='co-parent' then
                cycle := jsonb_set(cycle,'{handlingParentID}',to_jsonb(recipient.user_id::text));
            end if;
            if cycle->>'zoneID'<>f.time_zone then continue; end if;
            select array_agg(r.id) into prior_ids from tw_private.records r
                where r.family_id=f.id and r.kind='proposal' and r.payload->>'type'='cycle'
                  and r.payload->>'child'=saved.child_id::text;
            if prior_ids is not null then
                -- An earlier Stay Details screen could submit one sibling first.
                -- Adopt only its exact, still-current initial terms. Keep every
                -- historical decision and any separately edited proposal intact.
                if cardinality(prior_ids)=1 and exists (
                    select 1 from tw_private.records r
                    left join tw_private.custody_setup_items i on i.record_id=r.id
                    where r.id=prior_ids[1] and i.initial_review_id is null and r.author_membership=sender.id
                      and r.payload->>'proposer'=sender.user_id::text and r.payload->>'status'='pending'
                      and r.payload->>'baseRevision'=f.schedule_revision::text
                      and r.payload->>'custodySetupMode' is not distinct from saved.plan->>'setupMode'
                      and (r.payload->>'cycle')::jsonb=cycle
                ) then
                    insert into tw_private.custody_setup_items(record_id,batch_id) values(prior_ids[1],recipient.id)
                        on conflict(record_id) do update set batch_id=excluded.batch_id;
                end if;
                continue;
            end if;
            proposal := jsonb_strip_nulls(jsonb_build_object(
                'type','cycle','child',saved.child_id::text,'status','pending','proposer',sender.user_id::text,
                'baseRevision',f.schedule_revision::text,'start',cycle->>'anchor','title',cycle->>'pattern','cycle',cycle::text,
                'custodySetupMode',saved.plan->>'setupMode',
                'calendarCaregiverIDs',jsonb_build_object(sender.user_id,sender.user_id,recipient.user_id,'co-parent')::text,
                'caregiverNames',jsonb_build_object(sender.user_id,sender.display_name,recipient.user_id,recipient.display_name)::text
            ));
            perform tw_private.check_child(f.id,saved.child_id::text);
            perform tw_private.check_proposal(f,sender,null,proposal);
            insert into tw_private.records(id,family_id,kind,author,author_membership,payload)
                values(gen_random_uuid(),f.id,'proposal',sender.user_id,sender.id,proposal) returning id into proposed;
            insert into tw_private.custody_setup_items(record_id,batch_id) values(proposed,recipient.id);
        end loop;
        perform tw_private.group_initial_rotation_batch(recipient.id,sender,recipient);
    end if;
    return (select coalesce(jsonb_agg(tw_private.record_json(r,caller) order by r.id),'[]'::jsonb)
        from tw_private.initial_rotation_reviews g join tw_private.custody_setup_items i on i.initial_review_id=g.id
        join tw_private.records r on r.id=i.record_id
        where g.family_id=f.id and g.recipient_member=recipient.id and r.payload->>'status'='pending');
end $$;

-- An outdated client or generic proposal editor cannot consent to a single
-- sibling or change the terms behind a reviewed group. The receipt is writable
-- only inside the group decision transaction; a failed decision rolls it back.
alter function tw_private.check_proposal(tw_private.families,tw_private.members,tw_private.records,jsonb)
    rename to check_proposal_without_initial_review;
create function tw_private.check_proposal(f tw_private.families,m tw_private.members,old tw_private.records,data jsonb)
returns void language plpgsql set search_path = '' as $$
begin
    if old.id is not null and exists (
        select 1 from tw_private.custody_setup_items i join tw_private.initial_rotation_reviews g on g.id=i.initial_review_id
        where i.record_id=old.id and (g.accepted_revisions is null or g.recipient_member<>m.id
            or data->>'status' is distinct from 'approved')
    ) then raise exception 'Open the initial schedule review to decide for its listed children.' using errcode='42501'; end if;
    perform tw_private.check_proposal_without_initial_review(f,m,old,data);
end $$;

-- The existing batch trigger advances sibling base revisions after each write.
-- Keep that batch intact if a later editor regroups other children's proposals.
create function tw_private.keep_initial_rotation_batch() returns trigger language plpgsql set search_path = '' as $$
begin
    new.batch_id := old.batch_id;
    return new;
end $$;
create trigger keep_initial_rotation_batch before update of batch_id on tw_private.custody_setup_items
    for each row when (old.initial_review_id is not null and new.batch_id is distinct from old.batch_id)
    execute function tw_private.keep_initial_rotation_batch();

create function public.accept_initial_rotation_review(p_family_id uuid,p_review_id uuid,p_expected_revisions jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    recipient tw_private.members;
    review tw_private.initial_rotation_reviews;
    current_revisions jsonb;
    all_pending boolean;
    child_record uuid;
    r tw_private.records;
begin
    perform 1 from tw_private.families where id=p_family_id for update;
    recipient := tw_private.parent(p_family_id);
    select * into review from tw_private.initial_rotation_reviews
        where id=p_review_id and family_id=p_family_id and recipient_member=recipient.id;
    if not found then raise exception 'Only the addressed co-parent can accept this schedule.' using errcode='42501'; end if;
    if jsonb_typeof(p_expected_revisions) is distinct from 'object' or p_expected_revisions='{}' then
        raise exception 'Review the listed children and dates again.' using errcode='40001';
    end if;
    if review.accepted_revisions is null then
        select jsonb_object_agg(r0.id::text,r0.revision),bool_and(r0.payload->>'status'='pending')
        into current_revisions,all_pending
        from tw_private.custody_setup_items i join tw_private.records r0 on r0.id=i.record_id
        where i.initial_review_id=review.id and r0.family_id=p_family_id;
        if p_expected_revisions is distinct from current_revisions or all_pending is distinct from true then
            raise exception 'The initial schedule changed. Review the listed children and dates again.' using errcode='40001';
        end if;
        update tw_private.initial_rotation_reviews set accepted_revisions=current_revisions where id=review.id;
        for child_record in select i.record_id from tw_private.custody_setup_items i where i.initial_review_id=review.id order by i.record_id
        loop
            -- Reread the sibling after the preceding approval advanced its base.
            select * into strict r from tw_private.records where id=child_record and family_id=p_family_id;
            perform public.put_record(p_family_id,r.id,'proposal',r.payload || '{"status":"approved"}','{}',r.revision,gen_random_uuid());
        end loop;
    elsif review.accepted_revisions is distinct from p_expected_revisions then
        raise exception 'This schedule decision has already been recorded. Refresh the calendar.' using errcode='40001';
    end if;
    return (select jsonb_agg(tw_private.record_json(r0,recipient) order by r0.id)
            from tw_private.custody_setup_items i join tw_private.records r0 on r0.id=i.record_id where i.initial_review_id=review.id);
end $$;

revoke all on function tw_private.group_initial_rotation_batch(uuid,tw_private.members,tw_private.members),
    tw_private.review_invited_calendar(),tw_private.keep_initial_rotation_batch(),
    tw_private.record_json(tw_private.records,tw_private.members),
    tw_private.check_proposal(tw_private.families,tw_private.members,tw_private.records,jsonb),
    public.ensure_initial_rotation_reviews(uuid),public.accept_initial_rotation_review(uuid,uuid,jsonb)
    from public,anon,authenticated;
grant execute on function public.ensure_initial_rotation_reviews(uuid),public.accept_initial_rotation_review(uuid,uuid,jsonb) to authenticated;
