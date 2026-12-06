begin;
create function pg_temp.assert_swap(ok boolean, label text) returns void language plpgsql as $$
begin if ok is distinct from true then raise exception 'Stay swap: %', label; end if; end $$;

do $$
declare
    mom uuid:=gen_random_uuid(); dad uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
    everett uuid:=gen_random_uuid(); avery uuid:=gen_random_uuid(); riley uuid:=gen_random_uuid(); quinn uuid:=gen_random_uuid();
    family uuid; invite text; join_id uuid; child uuid; cycle jsonb; rev integer:=0;
    request_id uuid:=gen_random_uuid(); op uuid:=gen_random_uuid(); decision_op uuid:=gen_random_uuid();
    rid uuid; p jsonb; request jsonb; ids text; receipt jsonb; start_day date:='2026-11-07'; return_day date:='2026-11-12';
    legacy_revision integer;
begin
    insert into auth.users(id) values (mom),(dad),(outsider);
    insert into tw_private.pilot_organizers(user_id) values (mom);
    perform set_config('request.jwt.claim.sub',mom::text,true);
    family:=public.create_family('Stay swap test','America/Chicago','Mom');
    invite:=public.issue_invite(family,'parent');
    perform set_config('request.jwt.claim.sub',dad::text,true);
    join_id:=(public.claim_invite(invite,'Dad')->>'id')::uuid;
    perform set_config('request.jwt.claim.sub',mom::text,true);
    perform public.decide_invite(join_id,true);
    cycle:=jsonb_build_object('pattern','Alternating weeks','anchor','2026-11-01','zoneID','America/Chicago',
                              'parentA',mom,'parentB',dad,'startsWithA',true,'alternateChoiceA',true,'blocks','[]'::jsonb);
    foreach child in array array[everett,avery,riley,quinn] loop
        rid:=gen_random_uuid();
        perform set_config('request.jwt.claim.sub',mom::text,true);
        perform public.put_record(family,child,'child','{"name":"Fixture child"}','{}',0,gen_random_uuid());
        p:=jsonb_build_object('type','cycle','status','pending','child',child,'start','2026-11-01','baseRevision',rev::text,
                              'proposer',mom,'cycle',(cycle || jsonb_build_object('startsWithA',child<>riley))::text);
        perform public.put_record(family,rid,'proposal',p,'{}',0,gen_random_uuid());
        perform set_config('request.jwt.claim.sub',dad::text,true);
        perform public.put_record(family,rid,'proposal',p || '{"status":"approved"}','{}',1,gen_random_uuid());
        rev:=rev+1;
    end loop;

    ids:=jsonb_build_array(everett,avery)::text;
    request:=jsonb_build_object('type','swap','title','Swap days','proposer',dad,'status','pending','baseRevision',rev::text,
                               'child',everett,'childIDs',ids,'start',start_day,'returnNight',return_day,
                               'replacement',dad,'returnReplacement',mom);
    -- Simulate rows from before the server stamped the current offer. Only
    -- the original, uncountered offer can recover its sent date from created_at.
    foreach legacy_revision in array array[1,3] loop
        rid:=gen_random_uuid();
        perform public.put_record(family,rid,'proposal',request,'{}',0,gen_random_uuid());
        alter table tw_private.records disable trigger stamp_schedule_request;
        update tw_private.records set payload=payload-array['submittedAt','recipient'], revision=legacy_revision,
               created_at='2026-10-31T17:30:00Z' where id=rid;
        alter table tw_private.records enable trigger stamp_schedule_request;
        receipt:=public.put_record(family,rid,'proposal',request || '{"start":"2026-11-06"}','{}',legacy_revision,gen_random_uuid());
        if legacy_revision=1 then
            perform pg_temp.assert_swap(receipt->'payload'->>'submittedAt'='2026-10-31T17:30:00.000Z','original sent date lost on legacy edit');
        else
            perform pg_temp.assert_swap(not (receipt->'payload' ? 'submittedAt'),'invented sent date on an ambiguous legacy edit');
        end if;
        perform public.put_record(family,rid,'proposal',(receipt->'payload') || '{"status":"withdrawn"}','{}',legacy_revision+1,gen_random_uuid());
    end loop;
    begin
        perform public.put_record(family,request_id,'proposal',request ||
            jsonb_build_object('childIDs',jsonb_build_array(everett,riley)::text),'{}',0,op);
        raise exception 'Sibling with different nights accepted' using errcode='P0002';
    exception when serialization_failure then null; end;
    begin
        perform public.put_record(family,request_id,'proposal',request || jsonb_build_object('returnNight',start_day),'{}',0,op);
        raise exception 'One night swapped with itself' using errcode='P0002';
    exception when raise_exception then null; end;
    begin
        perform public.put_record(family,request_id,'proposal',request ||
            jsonb_build_object('childIDs',jsonb_build_array(everett,outsider)::text),'{}',0,op);
        raise exception 'Out-of-family child accepted' using errcode='P0002';
    exception when raise_exception then null; end;
    perform pg_temp.assert_swap(not exists(select 1 from tw_private.records where id=request_id), 'invalid children created a partial request');
    perform pg_temp.assert_swap(not exists(select 1 from tw_private.receipts where operation_id=op), 'failed request consumed its receipt');

    receipt:=public.put_record(family,request_id,'proposal',request,'{}',0,op);
    perform pg_temp.assert_swap(public.put_record(family,request_id,'proposal',request,'{}',0,op)=receipt,'replay duplicated request');
    foreach child in array array[everett,avery] loop
        perform pg_temp.assert_swap(tw_private.approved_overnight(family,child,start_day)=mom
               and tw_private.approved_overnight(family,child,return_day)=dad,'pending changed calendar');
    end loop;
    begin
        perform public.put_record(family,request_id,'proposal',request || '{"status":"approved"}','{}',1,decision_op);
        raise exception 'Sender approved own swap' using errcode='P0002';
    exception when insufficient_privilege then null; end;
    perform set_config('request.jwt.claim.sub',mom::text,true);
    begin
        perform public.delete_record(family,avery,1,gen_random_uuid());
        raise exception 'Removed referenced sibling' using errcode='P0002';
    exception when raise_exception then null; end;
    begin
        perform public.put_record(family,request_id,'proposal',request || '{"status":"approved"}' ||
             jsonb_build_object('childIDs',jsonb_build_array(everett)::text),'{}',1,decision_op);
        raise exception 'Decision changed participants' using errcode='P0002';
    exception when raise_exception then null; end;
    receipt:=public.put_record(family,request_id,'proposal',request || '{"status":"approved"}','{}',1,decision_op);
    perform pg_temp.assert_swap(public.put_record(family,request_id,'proposal',request || '{"status":"approved"}','{}',1,decision_op)=receipt,
                                'approval replay changed result');
    perform pg_temp.assert_swap((select schedule_revision=rev+1 from tw_private.families where id=family),'one approval advanced multiple revisions');
    foreach child in array array[everett,avery] loop
        perform pg_temp.assert_swap(tw_private.approved_overnight(family,child,start_day)=dad
               and tw_private.approved_overnight(family,child,return_day)=mom,'approved legs missing');
        perform pg_temp.assert_swap(tw_private.approved_overnight(family,child,'2026-11-09')=dad,'night between legs changed');
    end loop;
    perform pg_temp.assert_swap(tw_private.approved_overnight(family,riley,start_day)=dad and
                                tw_private.approved_overnight(family,riley,return_day)=mom,'unselected sibling changed');
    perform pg_temp.assert_swap(tw_private.approved_overnight(family,quinn,start_day)=mom and
                                tw_private.approved_overnight(family,quinn,return_day)=dad,'included every family child');
    perform pg_temp.assert_swap((select count(*)=2 from tw_private.outbox where record_id=request_id),'duplicate notifications');

    -- Discrete nights may be entered in reverse order. A later schedule agreement makes this one stale.
    request_id:=gen_random_uuid();
    request:=request || jsonb_build_object('proposer',mom,'start',return_day,'returnNight',start_day,'baseRevision',(rev+1)::text);
    perform public.put_record(family,request_id,'proposal',request,'{}',0,gen_random_uuid());
    rid:=gen_random_uuid();
    p:=jsonb_build_object('type','exception','status','pending','child',quinn,'start','2026-12-01','end','2026-12-01',
                          'replacement',mom,'proposer',mom,'baseRevision',(rev+1)::text);
    perform public.put_record(family,rid,'proposal',p,'{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',dad::text,true);
    perform public.put_record(family,rid,'proposal',p || '{"status":"approved"}','{}',1,gen_random_uuid());
    begin
        perform public.put_record(family,request_id,'proposal',request || '{"status":"approved"}','{}',1,gen_random_uuid());
        raise exception 'Accepted stale swap' using errcode='P0002';
    exception when raise_exception then null; end;
    perform pg_temp.assert_swap((select payload->>'status'='pending' from tw_private.records where id=request_id),'stale decision partially committed');
    perform public.put_record(family,request_id,'proposal',request || '{"status":"declined"}','{}',1,gen_random_uuid());
    foreach child in array array[everett,avery] loop
        perform pg_temp.assert_swap(tw_private.approved_overnight(family,child,start_day)=dad and
                                    tw_private.approved_overnight(family,child,return_day)=mom,'decline changed assignments');
    end loop;

    -- Quinn shares these rotations except for one later selected night.
    select schedule_revision into rev from tw_private.families where id=family;
    perform set_config('request.jwt.claim.sub',mom::text,true);
    rid:=gen_random_uuid();
    p:=jsonb_build_object('type','exception','status','pending','child',quinn,'start','2026-12-13','end','2026-12-13',
                         'replacement',dad,'proposer',mom,'baseRevision',rev::text);
    perform public.put_record(family,rid,'proposal',p,'{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',dad::text,true);
    perform public.put_record(family,rid,'proposal',p || '{"status":"approved"}','{}',1,gen_random_uuid());
    rev:=rev+1;
    request_id:=gen_random_uuid(); op:=gen_random_uuid(); decision_op:=gen_random_uuid();
    request:=jsonb_build_object('type','swap','title','Swap days','proposer',dad,'status','pending','baseRevision',rev::text,
        'child',everett,'childIDs',ids,'start','2026-11-29','returnNight','2026-11-24','replacement',dad,'returnReplacement',mom,
        'firstNights','["2026-11-29","2026-12-02","2026-12-13"]','returnNights','["2026-11-24","2026-12-08"]');
    begin
        perform public.put_record(family,request_id,'proposal',request ||
            jsonb_build_object('childIDs',jsonb_build_array(everett,avery,quinn)::text),'{}',0,op);
        raise exception 'Ineligible sibling on last night accepted' using errcode='P0002';
    exception when serialization_failure then
        perform pg_temp.assert_swap(sqlerrm like '%2026-12-13%', 'conflict should identify the exact night');
    end;
    begin
        perform public.put_record(family,request_id,'proposal',request ||
            jsonb_build_object('returnNights','["2026-11-24","2026-12-02"]'),'{}',0,op);
        raise exception 'One night appeared in both legs' using errcode='P0002';
    exception when raise_exception then null; end;
    begin
        perform public.put_record(family,request_id,'proposal',request ||
            jsonb_build_object('firstNights','["2026-11-29","2026-11-29"]'),'{}',0,op);
        raise exception 'Duplicate night accepted' using errcode='P0002';
    exception when raise_exception then null; end;
    perform pg_temp.assert_swap(not exists(select 1 from tw_private.records where id=request_id),'invalid multi-night request saved');
    receipt:=public.put_record(family,request_id,'proposal',request,'{}',0,op);
    perform pg_temp.assert_swap(public.put_record(family,request_id,'proposal',request,'{}',0,op)=receipt,'duplicate multi-night submission');
    foreach child in array array[everett,avery] loop
        perform pg_temp.assert_swap(tw_private.approved_overnight(family,child,'2026-12-02')=mom and
                                    tw_private.approved_overnight(family,child,'2026-12-08')=dad, 'pending multi-night swap changed overnight');
    end loop;
    perform set_config('request.jwt.claim.sub',mom::text,true);
    begin
        perform public.put_record(family,request_id,'proposal',request ||
            jsonb_build_object('status','approved','firstNights','["2026-11-29"]'),'{}',1,decision_op);
        raise exception 'Accepted partial swap' using errcode='P0002';
    exception when raise_exception then null; end;
    receipt:=public.put_record(family,request_id,'proposal',request || '{"status":"approved"}','{}',1,decision_op);
    perform pg_temp.assert_swap(public.put_record(family,request_id,'proposal',request || '{"status":"approved"}','{}',1,decision_op)=receipt,
                                'duplicate multi-night approval');
    foreach child in array array[everett,avery] loop
        perform pg_temp.assert_swap(not exists(select 1 from jsonb_array_elements_text((request->>'firstNights')::jsonb)
             where tw_private.approved_overnight(family,child,value::date) is distinct from dad), 'missing night on first leg');
        perform pg_temp.assert_swap(not exists(select 1 from jsonb_array_elements_text((request->>'returnNights')::jsonb)
             where tw_private.approved_overnight(family,child,value::date) is distinct from mom), 'missing night on second leg');
        perform pg_temp.assert_swap(tw_private.approved_overnight(family,child,'2026-12-01')=mom and
                                    tw_private.approved_overnight(family,child,'2026-12-07')=dad, 'unselected night changed');
    end loop;
    perform pg_temp.assert_swap(tw_private.approved_overnight(family,quinn,'2026-12-02')=mom, 'unselected child changed');
    perform pg_temp.assert_swap((select schedule_revision=rev+1 from tw_private.families where id=family), 'multi-night approval advanced extra revisions');
    perform pg_temp.assert_swap((select count(*)=2 from tw_private.outbox where record_id=request_id), 'duplicate multi-night notifications');
end $$;
rollback;
