-- A queued post names the guest membership the author actually selected.
-- Read that membership under the same family lock used by join, leave, revoke and put_record.
create function public.create_queued_story(
    p_family_id uuid, p_id uuid, p_kind text, p_payload jsonb, p_recipients uuid[],
    p_expected_revision bigint, p_operation_id uuid, p_recipient_memberships jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    caller tw_private.members;
    submitted jsonb;
    current_audience jsonb;
    submitted_count integer;
    current_count integer;
begin
    perform 1 from tw_private.families where id=p_family_id for update;
    caller := tw_private.member(p_family_id);
    if caller.role='viewer' or (caller.role='contributor' and cardinality(p_recipients)>0) then
        raise exception 'Write denied' using errcode='42501';
    end if;
    if p_kind is distinct from 'story' or p_expected_revision is distinct from 0 then
        raise exception 'Queued stories require a new story record';
    end if;
    if jsonb_typeof(p_recipient_memberships) is distinct from 'object' or p_recipients is null then
        raise exception 'Story audience changed. Review recipients before publishing.' using errcode='PT409';
    end if;

    -- put_record validates the original idempotency signature and current visibility.
    -- A committed retry can acknowledge the record after a guest leaves. It never assigns a new audience.
    if not exists(select 1 from tw_private.receipts where user_id=caller.user_id and operation_id=p_operation_id) then
        select coalesce(jsonb_object_agg(lower(key),lower(value)), '{}'), count(*)
            into submitted, submitted_count from jsonb_each_text(p_recipient_memberships);
        select coalesce(jsonb_object_agg(m.user_id::text,m.id::text), '{}'), count(*)
            into current_audience, current_count from tw_private.members m
            where m.family_id=p_family_id and m.user_id=any(p_recipients)
              and m.ended_at is null and m.role in ('viewer','contributor');
        if submitted is distinct from current_audience or submitted_count<>current_count or current_count<>cardinality(p_recipients) then
            raise exception 'Story audience changed. Review recipients before publishing.' using errcode='PT409';
        end if;
    end if;
    return public.put_record(p_family_id,p_id,p_kind,p_payload,p_recipients,p_expected_revision,p_operation_id);
end $$;
revoke all on function public.create_queued_story(uuid,uuid,text,jsonb,uuid[],bigint,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.create_queued_story(uuid,uuid,text,jsonb,uuid[],bigint,uuid,jsonb) to authenticated;
