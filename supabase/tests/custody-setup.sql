begin;
create function pg_temp.check_setup(ok boolean, label text) returns void language plpgsql as $$
begin if ok is distinct from true then raise exception 'Custody setup: %', label; end if; end $$;

do $$
declare
    a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); outsider uuid := gen_random_uuid();
    c1 uuid := gen_random_uuid(); c2 uuid := gen_random_uuid(); r1 uuid := gen_random_uuid(); r2 uuid := gen_random_uuid();
    op uuid := gen_random_uuid(); f uuid; invite text; request uuid; cycle jsonb; payload jsonb;
    children uuid[] := array[c1,c2]; items jsonb; bad jsonb; result jsonb; decision jsonb; pending jsonb;
    previous1 uuid := gen_random_uuid(); previous2 uuid := gen_random_uuid();
    partial_op uuid := gen_random_uuid(); check_op uuid := gen_random_uuid(); partial_items jsonb;
    amendment_op uuid := gen_random_uuid(); amendment jsonb; invalid_minute jsonb;
    c3 uuid := gen_random_uuid(); edit_op uuid := gen_random_uuid(); e1 uuid := gen_random_uuid(); e2 uuid := gen_random_uuid();
begin
    insert into auth.users(id) values (a), (b), (outsider);
    insert into tw_private.pilot_organizers(user_id) values (a);
    perform set_config('request.jwt.claim.sub', a::text, true);
    f := public.create_family('Schedule test', 'America/Chicago', 'Parent A');
    invite := public.issue_invite(f, 'parent');
    perform set_config('request.jwt.claim.sub', b::text, true);
    request := (public.claim_invite(invite, 'Parent B')->>'id')::uuid;
    perform set_config('request.jwt.claim.sub', a::text, true);
    perform public.decide_invite(request, true);
    perform public.put_record(f,c1,'child','{"name":"Everett Sherlund"}','{}',0,gen_random_uuid());
    perform public.put_record(f,c2,'child','{"name":"Avery Sherlund"}','{}',0,gen_random_uuid());
    cycle := jsonb_build_object('pattern','2–2–3','anchor','2026-11-30','parentA',a,'parentB',b,'zoneID','America/Chicago',
                                'startsWithA',true,'alternateChoiceA',true,'blocks','[]'::jsonb);
    payload := jsonb_build_object('type','cycle','status','pending','proposer',a,'baseRevision','0',
                                  'start','2026-11-30','child',c1,'cycle',cycle::text,'title','2–2–3');
    items := jsonb_build_array(jsonb_build_object('id',r1,'payload',payload || jsonb_build_object(
            'cycle',(cycle || '{"startsAtFirstBlock":true}')::text)),
            jsonb_build_object('id',r2,'payload',payload || jsonb_build_object('child',c2,
                'cycle',(cycle || '{"pattern":"Alternating weeks","startsWithA":false}')::text,'title','Alternating weeks')));
    bad := jsonb_set(items,'{1,payload,cycle}',to_jsonb((cycle || '{"zoneID":"Unknown"}')::text));
    begin
        perform public.submit_custody_setup(f,op,children,bad);
        raise exception 'Invalid sibling unexpectedly saved' using errcode='P0002';
    exception when raise_exception then null; end;
    perform pg_temp.check_setup(not exists(select 1 from tw_private.records where id in (r1,r2)), 'partial write after invalid final child');
    perform pg_temp.check_setup(not exists(select 1 from tw_private.receipts where operation_id = op), 'failed request consumed its id');
    bad := jsonb_set(items,'{0,payload,cycle}',to_jsonb((cycle || '{"startsAtFirstBlock":"true"}')::text));
    begin
        perform public.submit_custody_setup(f,op,children,bad);
        raise exception 'Invalid rotation phase unexpectedly saved' using errcode='P0002';
    exception when check_violation then null; end;
    for invalid_minute in select value from jsonb_array_elements('[1440,-1,5.5,"540",false]') loop
        bad := jsonb_set(items,'{0,payload,cycle}',to_jsonb((cycle || jsonb_build_object('initialPickupMinute',invalid_minute))::text));
        begin
            perform public.submit_custody_setup(f,op,children,bad);
            raise exception 'Invalid initial pickup accepted' using errcode='P0002';
        exception when check_violation then null; end;
    end loop;
    begin
        perform public.submit_custody_setup(f,op,children,items - 1);
        raise exception 'Full child list concealed a missing rotation' using errcode='P0002';
    exception when serialization_failure then null; end;
    perform pg_temp.check_setup(not exists(select 1 from tw_private.records where id=r1), 'incomplete family committed first proposal');
    perform pg_temp.check_setup(not exists(select 1 from tw_private.receipts where operation_id=op), 'incomplete family committed receipt');

    -- Omitting a sibling with an existing pending rotation is legitimate. A new submission must
    -- recheck after that sibling is declined. A replay of the acknowledged write keeps its receipt.
    perform public.put_record(f,previous2,'proposal',items->1->'payload','{}',0,gen_random_uuid());
    partial_items := jsonb_build_array(jsonb_build_object('id',previous1,'payload',items->0->'payload'));
    result := public.submit_custody_setup(f,partial_op,children,partial_items);
    perform pg_temp.check_setup(jsonb_array_length(result)=1, 'existing sibling did not satisfy family scope');
    perform pg_temp.check_setup(public.submit_custody_setup(f,check_op,children,'[]')='[]', 'fully pending family failed validation');
    perform pg_temp.check_setup(not exists(select 1 from tw_private.receipts where operation_id=check_op), 'check-only call stored a receipt');
    perform set_config('request.jwt.claim.sub', b::text, true);
    perform public.put_record(f,previous2,'proposal',(items->1->'payload') || '{"status":"declined"}','{}',1,gen_random_uuid());
    perform public.put_record(f,previous1,'proposal',(items->0->'payload') || '{"status":"declined"}','{}',1,gen_random_uuid());
    perform set_config('request.jwt.claim.sub', a::text, true);
    result := public.submit_custody_setup(f,partial_op,children,partial_items);
    perform pg_temp.check_setup(result->0->'payload'->>'status'='declined', 'lost-response replay revalidated later decisions');
    begin
        perform public.submit_custody_setup(f,op,children,items - 1);
        raise exception 'Declined sibling accepted as ready' using errcode='P0002';
    exception when serialization_failure then null; end;
    begin
        perform public.submit_custody_setup(f,check_op,children,'[]');
        raise exception 'Stale cached family passed check-only Save' using errcode='P0002';
    exception when serialization_failure then null; end;
    begin
        perform public.submit_custody_setup(f,op,array[c1],items);
        raise exception 'Incomplete child scope accepted' using errcode='P0002';
    exception when serialization_failure then null; end;
    perform set_config('request.jwt.claim.sub', outsider::text, true);
    begin
        perform public.submit_custody_setup(f,op,children,items);
        raise exception 'Unrelated member saved' using errcode='P0002';
    exception when insufficient_privilege then null; end;
    perform set_config('request.jwt.claim.sub', a::text, true);
    result := public.submit_custody_setup(f,op,children,items);
    perform pg_temp.check_setup(jsonb_array_length(result)=2, 'missing pending rotations');
    perform pg_temp.check_setup(public.submit_custody_setup(f,op,children,items)=result, 'lost response replay created new records');
    perform pg_temp.check_setup((select count(*) from tw_private.outbox where record_id in (r1,r2))=2, 'replay repeated notifications');
    begin
        perform public.submit_custody_setup(f,gen_random_uuid(),children,items);
        raise exception 'Concurrent duplicate accepted' using errcode='P0002';
    exception when serialization_failure then null; end;
    amendment := jsonb_build_array(jsonb_set(items->0, '{payload,cycle}',
        to_jsonb((cycle || '{"startsAtFirstBlock":true,"handoffMinute":600,"initialPickupMinute":540}')::text))
        || '{"expectedRevision":1}');
    perform set_config('request.jwt.claim.sub', b::text, true);
    begin
        perform public.submit_custody_setup(f,amendment_op,children,amendment);
        raise exception 'Other parent altered a pending rotation' using errcode='P0002';
    exception when insufficient_privilege then null; end;
    perform set_config('request.jwt.claim.sub', a::text, true);
    bad := amendment || jsonb_build_array((items->1) || '{"expectedRevision":99}');
    begin
        perform public.submit_custody_setup(f,amendment_op,children,bad);
        raise exception 'Stale sibling revision accepted' using errcode='P0002';
    exception when serialization_failure then null; end;
    perform pg_temp.check_setup((select revision=1 from tw_private.records where id=r1), 'first edit leaked through failed family batch');
    result := public.submit_custody_setup(f,amendment_op,children,amendment);
    perform pg_temp.check_setup(result->0->>'id'=r1::text and result->0->>'revision'='2', 'amendment duplicated the pending proposal');
    perform pg_temp.check_setup(public.submit_custody_setup(f,amendment_op,children,amendment)=result, 'retry re-applied the correction');
    perform pg_temp.check_setup((select count(*) from tw_private.outbox where record_id in (r1,r2))=3, 'amendment was repeatedly notified');
    decision := (amendment->0->'payload') || '{"status":"approved"}';
    begin
        perform public.put_record(f,r1,'proposal',decision,'{}',2,gen_random_uuid());
        raise exception 'Parent approved their own schedule' using errcode='P0002';
    exception when insufficient_privilege then null; end;
    perform set_config('request.jwt.claim.sub', b::text, true);
    begin
        perform public.put_record(f,r1,'proposal',(items->0->'payload') || '{"status":"approved"}','{}',1,gen_random_uuid());
        raise exception 'Old version approved after amendment' using errcode='P0002';
    exception when serialization_failure then null; end;
    result := public.put_record(f,r1,'proposal',decision,'{}',2,gen_random_uuid());
    perform pg_temp.check_setup((result->>'resolved_at')::timestamptz = statement_timestamp(), 'missing acceptance time');
    perform pg_temp.check_setup((select resolved_at is null from tw_private.records where id=r2), 'a pending sibling acquired a resolution date');
    select r.payload into pending from tw_private.records r where r.id=r2;
    perform pg_temp.check_setup(pending->>'baseRevision'='1' and pending->>'status'='pending', 'sibling readiness invalidated by independent approval');
    perform public.put_record(f,r2,'proposal',pending || '{"status":"approved"}','{}',2,gen_random_uuid());
    perform pg_temp.check_setup((select (r.payload->>'cycle')::jsonb->'startsAtFirstBlock' = 'true'::jsonb
                                from tw_private.records r where r.id=r1), 'approval lost the chosen rotation phase');
    perform pg_temp.check_setup((select (r.payload->>'cycle')::jsonb->>'initialPickupMinute' = '540'
                                from tw_private.records r where r.id=r1), 'approval lost explicit initial pickup');
    perform pg_temp.check_setup((select not ((r.payload->>'cycle')::jsonb ? 'startsAtFirstBlock')
                                from tw_private.records r where r.id=r2), 'approval added a phase marker to an older cycle');
    perform pg_temp.check_setup((select schedule_revision from tw_private.families where id=f)=2, 'approved sibling schedules disagree');
    perform set_config('request.jwt.claim.sub', a::text, true);
    result := public.submit_custody_setup(f,op,children,items);
    perform pg_temp.check_setup(public.submit_custody_setup(f,check_op,children,'[]')='[]', 'fully approved family failed validation');
    perform pg_temp.check_setup(result->0->'payload'->>'status'='approved' and result->1->'payload'->>'status'='approved', 'replaying a prior submit overwrote decisions');

    -- Calendar edits only the two selected siblings. The third has no custody schedule.
    perform public.put_record(f,c3,'child','{"name":"Riley Sherlund"}','{}',0,gen_random_uuid());
    items := jsonb_build_array(
        jsonb_build_object('id',e1,'payload',payload || jsonb_build_object('baseRevision','2','cycle',(cycle || '{"startsWithA":false}')::text)),
        jsonb_build_object('id',e2,'payload',payload || jsonb_build_object('baseRevision','2','child',c2,'cycle',(cycle || '{"startsWithA":false}')::text)));
    begin
        perform public.submit_custody_setup(f,edit_op,children,items);
        raise exception 'Incomplete onboarding scope accepted' using errcode='P0002';
    exception when serialization_failure then null; end;
    begin
        perform public.submit_custody_setup(f,edit_op,array[c1,outsider],items,false);
        raise exception 'Non-family child in Calendar scope accepted' using errcode='P0002';
    exception when serialization_failure then null; end;
    begin
        perform public.submit_custody_setup(f,edit_op,children,jsonb_set(items,'{1,payload,child}',to_jsonb(c3::text)),false);
        raise exception 'Proposal outside Calendar scope accepted' using errcode='P0002';
    exception when raise_exception then null; end;
    perform pg_temp.check_setup(not exists(select 1 from tw_private.records where id in (e1,e2)), 'partial Calendar write');
    result := public.submit_custody_setup(f,edit_op,children,items,false);
    perform pg_temp.check_setup(jsonb_array_length(result)=2,'missing scoped receipts');
    perform pg_temp.check_setup(public.submit_custody_setup(f,edit_op,children,items,false)=result,'scoped replay created new records');
    perform pg_temp.check_setup((select count(*) from tw_private.records r where r.id in (r1,r2) and r.payload->>'status'='approved')=2,'Calendar displaced accepted records');
    perform pg_temp.check_setup(not exists(select 1 from tw_private.records r where r.kind='proposal' and r.payload->>'child'=c3::text),'Calendar created a rotation for the third sibling');
    perform set_config('request.jwt.claim.sub',b::text,true);
    perform public.put_record(f,e2,'proposal',(items->1->'payload') || '{"status":"approved"}','{}',1,gen_random_uuid());
    select r.payload into pending from tw_private.records r where id=e1;
    perform pg_temp.check_setup(pending->>'baseRevision'='3','approving scoped siblings in reverse order failed');
    perform public.put_record(f,e1,'proposal',pending || '{"status":"approved"}','{}',2,gen_random_uuid());
end $$;
rollback;
