-- The organizer's first schedule uses the family's co-parent role before a
-- second account joins. Its backup belongs to the organizer's membership.
create table tw_private.organizer_calendar_plans (
    child_id uuid primary key references tw_private.records on delete cascade,
    organizer_member uuid not null references tw_private.members on delete cascade,
    organizer_sage boolean not null,
    plan jsonb not null
);
create index organizer_calendar_by_member on tw_private.organizer_calendar_plans(organizer_member);
create table tw_private.invited_calendar_plans (
    invite_id uuid not null references tw_private.parent_invitation_emails on delete cascade,
    child_id uuid not null references tw_private.records on delete cascade,
    plan jsonb not null,
    primary key(invite_id, child_id)
);
alter table tw_private.organizer_calendar_plans enable row level security;
alter table tw_private.invited_calendar_plans enable row level security;
revoke all on tw_private.organizer_calendar_plans, tw_private.invited_calendar_plans from public, anon, authenticated;

create function public.save_organizer_calendar(p_family_id uuid, p_plans jsonb, p_expected jsonb, p_organizer_sage boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
    f tw_private.families;
    m tw_private.members;
    item record;
    child uuid;
    previous jsonb;
    cycle jsonb;
    block jsonb;
    sage boolean;
begin
    select * into strict f from tw_private.families where id = p_family_id for update;
    m := tw_private.parent(f.id);
    if f.parent_departed or not exists (
        select 1 from tw_private.onboarding_family_operations where member_id=m.id and user_id=m.user_id
    ) or exists (select 1 from tw_private.members where family_id = f.id and role = 'parent' and ended_at is null and id <> m.id)
    then raise exception 'Your family changed. Reopen the schedule to review it.' using errcode = '42501'; end if;

    if jsonb_typeof(p_plans) is distinct from 'object' or p_plans = '{}' or
        jsonb_typeof(p_expected) is distinct from 'object' or p_organizer_sage is null then raise exception 'Missing schedules'; end if;
    select organizer_sage into sage from tw_private.organizer_calendar_plans where organizer_member = m.id limit 1;
    for item in select * from jsonb_each(p_plans) loop
        child := item.key::uuid;
        perform tw_private.check_child(f.id, child::text);
        if exists (select 1 from tw_private.records where family_id = f.id and kind = 'proposal'
            and payload->>'child' = child::text and payload->>'type' = 'cycle' and payload->>'status' in ('pending','approved'))
        then raise exception 'Review the shared schedule before changing it.'; end if;
        select plan into previous from tw_private.organizer_calendar_plans where child_id = child and organizer_member = m.id;
        if previous = item.value then continue; end if;
        if previous is distinct from (p_expected->item.key) then
            raise exception 'The saved schedule changed. Refresh and review it.' using errcode = '40001'; end if;
        cycle := item.value->'cycle';
        if (item.value - array['cycle','setupMode']) <> '{}' or length(item.value::text) > 8192
            or jsonb_typeof(cycle) is distinct from 'object'
            or (cycle - array['parentA','parentB','pattern','anchor','zoneID','startsWithA','alternateChoiceA','blocks',
                 'startsAtFirstBlock','handoffMinute','initialPickupMinute','initialPickupLocation','handoffLocation','handlingParentID']) <> '{}'
            or cycle->>'parentA' is distinct from m.user_id::text or cycle->>'parentB' is distinct from 'co-parent'
            or cycle->>'zoneID' is distinct from f.time_zone
            or (item.value ? 'setupMode' and coalesce(item.value->>'setupMode','') not in ('same','separate'))
            or coalesce(cycle->>'pattern','') not in ('2–2–3','Alternating weeks','2–2–5–5','Custom')
            or jsonb_typeof(cycle->'startsWithA') is distinct from 'boolean'
            or jsonb_typeof(cycle->'alternateChoiceA') is distinct from 'boolean'
            or (cycle ? 'startsAtFirstBlock' and jsonb_typeof(cycle->'startsAtFirstBlock') <> 'boolean')
            or (cycle ? 'handlingParentID' and coalesce(cycle->>'handlingParentID','') not in (m.user_id::text,'co-parent'))
            or exists (select 1 from jsonb_each(cycle) v where
                (v.key in ('initialPickupMinute','handoffMinute') and
                    (jsonb_typeof(v.value) <> 'number' or v.value::text !~ '^([0-9]{1,3}|1[0-3][0-9]{2}|14[0-3][0-9])$'))
                or (v.key in ('initialPickupLocation','handoffLocation') and jsonb_typeof(v.value) <> 'string'))
            or jsonb_typeof(cycle->'blocks') is distinct from 'array' or jsonb_array_length(cycle->'blocks') > 14
            or (cycle->>'pattern'='Custom' and jsonb_array_length(cycle->'blocks')=0)
        then raise exception 'Review the schedule and its caregivers.'; end if;
        perform tw_private.day_key(cycle->>'anchor');
        for block in select jsonb_array_elements(cycle->'blocks') loop
            if jsonb_typeof(block) is distinct from 'object' or (block - array['firstParent','days']) <> '{}'
                or jsonb_typeof(block->'firstParent') is distinct from 'boolean' or jsonb_typeof(block->'days') is distinct from 'number'
                or (block->>'days') !~ '^([1-9]|1[0-9]|2[0-8])$' then raise exception 'Invalid schedule blocks'; end if;
        end loop;
        insert into tw_private.organizer_calendar_plans values(child,m.id,coalesce(sage,p_organizer_sage),item.value)
            on conflict(child_id) do update set plan=excluded.plan where organizer_calendar_plans.organizer_member=m.id;
        if not found then raise exception 'Your family membership changed.' using errcode='42501'; end if;
    end loop;
end $$;
revoke all on function public.save_organizer_calendar(uuid,jsonb,jsonb,boolean) from public, anon, authenticated;
grant execute on function public.save_organizer_calendar(uuid,jsonb,jsonb,boolean) to authenticated;

-- An active parent can see the stable color assignment. Only the originating
-- membership can read the private organizer plan in its own membership response.
create or replace function public.get_memberships() returns jsonb language sql stable security definer set search_path = '' as $$
    select coalesce(jsonb_agg(to_jsonb(m) || jsonb_strip_nulls(jsonb_build_object(
        'is_setup_organizer', m.role='parent' and not f.parent_departed and exists (
            select 1 from tw_private.onboarding_family_operations op where op.user_id=m.user_id and op.member_id=m.member_id),
        'calendar_organizer', o.user_id, 'organizer_sage', o.sage,
        'organizer_plans', case when o.member_id=m.member_id then o.plans end))
        order by m.family_name,m.family_id),'[]') from tw_private.member_details m join tw_private.families f on f.id=m.family_id
    left join lateral (
        select owner.id as member_id, owner.user_id, bool_or(p.organizer_sage) as sage,
               jsonb_object_agg(p.child_id::text,p.plan) as plans
        from tw_private.members owner join tw_private.organizer_calendar_plans p on p.organizer_member=owner.id
        where m.role='parent' and owner.family_id=m.family_id and owner.ended_at is null
        group by owner.id,owner.user_id
    ) o on true
    where m.user_id=tw_private.actor()
$$;

-- Freeze only plans explicitly shared by the new calendar invitation. An
-- unaccepted email cannot disclose the snapshots or reserve a custody decision.
create function tw_private.snapshot_invited_calendar() returns trigger language plpgsql set search_path = '' as $$
begin
    insert into tw_private.invited_calendar_plans(invite_id,child_id,plan)
        select new.invite_id,child_id,plan from tw_private.organizer_calendar_plans where organizer_member=new.issuer;
    return null;
end $$;
create trigger snapshot_invited_calendar after insert on tw_private.parent_invitation_emails
    for each row when (new.share_setup_calendar) execute function tw_private.snapshot_invited_calendar();

create function tw_private.remove_departing_organizer_plans() returns trigger language plpgsql set search_path = '' as $$
begin
    delete from tw_private.organizer_calendar_plans where organizer_member=new.id;
    delete from tw_private.invited_calendar_plans p using tw_private.parent_invitation_emails e
        where p.invite_id=e.invite_id and e.issuer=new.id;
    return null;
end $$;
create trigger remove_departing_organizer_plans after update of ended_at on tw_private.members
    for each row when (old.ended_at is null and new.ended_at is not null and new.role='parent')
    execute function tw_private.remove_departing_organizer_plans();

-- This trigger runs inside explicit addressed acceptance, after verified identity
-- and seat checks and membership creation. Bind the saved role only now and
-- submit ordinary pending rotations; only the recipient can approve them.
create function tw_private.propose_invited_calendar() returns trigger language plpgsql set search_path = '' as $$
declare
    sender tw_private.members;
    recipient tw_private.members;
    f tw_private.families;
    item tw_private.invited_calendar_plans;
    cycle jsonb;
    proposal jsonb;
    proposal_id uuid;
begin
    select * into strict sender from tw_private.members where id=new.issuer and ended_at is null and role='parent';
    select * into strict recipient from tw_private.members where id=new.accepted_member_id and ended_at is null and role='parent' and family_id=sender.family_id;
    select * into strict f from tw_private.families where id=sender.family_id for update;
    for item in select * from tw_private.invited_calendar_plans where invite_id=new.invite_id loop
        cycle := item.plan->'cycle';
        if cycle->>'zoneID' <> f.time_zone or exists (
            select 1 from tw_private.records where family_id=f.id and kind='proposal' and payload->>'child'=item.child_id::text
            and payload->>'type'='cycle' and payload->>'status' in ('pending','approved')) then continue; end if;
        cycle := jsonb_set(cycle,'{parentB}',to_jsonb(recipient.user_id::text));
        if cycle->>'handlingParentID'='co-parent' then cycle:=jsonb_set(cycle,'{handlingParentID}',to_jsonb(recipient.user_id::text)); end if;
        proposal := jsonb_strip_nulls(jsonb_build_object('child',item.child_id::text,'type','cycle','status','pending',
            'proposer',sender.user_id::text,'baseRevision',f.schedule_revision::text,'start',cycle->>'anchor',
            'title',cycle->>'pattern','cycle',cycle::text,'custodySetupMode',item.plan->>'setupMode',
            'calendarCaregiverIDs',jsonb_build_object(sender.user_id,sender.user_id,recipient.user_id,'co-parent')::text,
            'caregiverNames',jsonb_build_object(sender.user_id,sender.display_name,recipient.user_id,recipient.display_name)::text));
        perform tw_private.check_proposal(f,sender,null,proposal);
        proposal_id := gen_random_uuid();
        insert into tw_private.records(id,family_id,kind,author,author_membership,payload)
            values(proposal_id,f.id,'proposal',sender.user_id,sender.id,proposal);
        insert into tw_private.custody_setup_items(record_id,batch_id) values(proposal_id,new.invite_id);
    end loop;
    delete from tw_private.invited_calendar_plans where invite_id=new.invite_id;
    return null;
end $$;
create trigger propose_invited_calendar after update of accepted_member_id on tw_private.parent_invitation_emails
    for each row when (new.share_setup_calendar and old.accepted_member_id is null and new.accepted_member_id is not null)
    execute function tw_private.propose_invited_calendar();
