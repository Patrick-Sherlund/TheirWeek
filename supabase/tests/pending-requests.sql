begin;

-- A previous release could store overlapping pending requests. Seed two such
-- records in the operator fixture, retaining the original wire shape.
alter table tw_private.records disable trigger stamp_schedule_request;
do $$
declare
    parent_a uuid := gen_random_uuid(); parent_b uuid := gen_random_uuid(); fid uuid;
    child uuid := gen_random_uuid(); change_a uuid := gen_random_uuid(); change_b uuid := gen_random_uuid();
    membership_a uuid; membership_b uuid; p jsonb; p2 jsonb;
begin
    insert into auth.users(id) values(parent_a),(parent_b);
    insert into tw_private.families(name,time_zone) values('Legacy requests','America/Chicago') returning id into fid;
    insert into tw_private.members(family_id,user_id,role,display_name) values(fid,parent_a,'parent','Patrick') returning id into membership_a;
    insert into tw_private.members(family_id,user_id,role,display_name) values(fid,parent_b,'parent','Alexis') returning id into membership_b;
    perform set_config('request.jwt.claim.sub',parent_a::text,true);
    perform public.put_record(fid,child,'child','{"name":"Legacy child"}','{}',0,gen_random_uuid());
    p := jsonb_build_object('type','exception','child',child,'start','2026-12-10','end','2026-12-12',
                            'replacement',parent_b,'baseRevision','0','status','pending','proposer',parent_a);
    p2 := p || jsonb_build_object('start','2026-12-12','end','2026-12-15','proposer',parent_b);
    insert into tw_private.records(id, family_id, kind, author, author_membership, payload) values
        (change_a,fid,'proposal',parent_a,membership_a,p),(change_b,fid,'proposal',parent_b,membership_b,p2);
    perform set_config('test.pending.family',fid::text,true);
    perform set_config('test.pending.a',change_a::text,true);
    perform set_config('test.pending.b',change_b::text,true);
end $$;
alter table tw_private.records enable trigger stamp_schedule_request;
do $$
declare fid uuid := current_setting('test.pending.family')::uuid;
    a tw_private.records; b tw_private.records; caller uuid; p jsonb; r uuid := gen_random_uuid();
    op uuid := gen_random_uuid(); err text; detail text; decision jsonb;
begin
    select * into strict a from tw_private.records where id=current_setting('test.pending.a')::uuid;
    select * into strict b from tw_private.records where id=current_setting('test.pending.b')::uuid;
    caller := a.author;
    p := jsonb_build_object('type','pickup','child',a.payload->>'child','start','2026-12-12',
        'pickupMinute','510','baseRevision','0','recipient',caller,'submittedAt','1900-01-01',
        'status','pending','proposer',caller,'replacement',caller);
    begin
        perform public.put_record(fid,r,'proposal',p,'{}',0,op);
        raise exception 'Legacy overlaps did not reserve the date';
    exception when sqlstate 'PT409' then
        get stacked diagnostics err = message_text, detail = pg_exception_detail;
        if position('2026-12-12' in err)=0 or detail not in (a.id::text,b.id::text) then raise; end if;
    end;
    decision := public.put_record(fid,a.id,'proposal',a.payload || '{"status":"withdrawn"}','{}',1,gen_random_uuid());
    if (decision->>'resolved_at')::timestamptz is distinct from statement_timestamp() then
        raise exception 'Withdrawal receipt omitted the decision time';
    end if;
    begin
        perform public.put_record(fid,r,'proposal',p,'{}',0,op);
        raise exception 'Releasing one legacy request released both';
    exception when sqlstate 'PT409' then
        get stacked diagnostics detail = pg_exception_detail;
        if detail <> b.id::text then raise; end if;
    end;
    decision := public.put_record(fid,b.id,'proposal',b.payload || '{"status":"declined"}','{}',1,gen_random_uuid());
    if (decision->>'resolved_at')::timestamptz is distinct from statement_timestamp() then
        raise exception 'Decline receipt omitted the decision time';
    end if;
    perform public.put_record(fid,r,'proposal',p,'{}',0,op);
    if not exists(select 1 from tw_private.records where id=r and payload->>'recipient'=b.author::text
        and payload->>'submittedAt'<>'1900-01-01') then raise exception 'Client supplied receipt metadata was trusted'; end if;
    -- A departure releases both handoff and overnight requests, even when the
    -- departing parent is the replacement caregiver on the old overnight.
    perform public.put_record(fid,gen_random_uuid(),'proposal',a.payload || '{"start":"2026-12-01","end":"2026-12-01"}',
                             '{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',b.author::text,true);
    perform public.leave_family(fid);
    if exists(select 1 from tw_private.records where family_id=fid and kind='proposal' and payload->>'status'='pending') then
        raise exception 'A departure left a household date reserved';
    end if;
    if exists(select 1 from tw_private.records where family_id=fid and kind='proposal' and resolved_at is null) then
        raise exception 'A departure withdrew a request without a resolution time';
    end if;
end $$;
rollback;
