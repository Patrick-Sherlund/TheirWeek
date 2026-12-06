begin;
create function pg_temp.check_handoff(ok boolean, label text) returns void language plpgsql as $$
begin if ok is distinct from true then raise exception 'Handoff: %',label; end if; end $$;

do $$
declare
    patrick uuid:=gen_random_uuid(); alexis uuid:=gen_random_uuid(); morgan uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
    ids uuid[]:=array[gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid()];
    child_names text[]:=array['Everett','Elijah','Jordon','Julio'];
    family uuid; invite text; join_id uuid; cycle jsonb; terms jsonb; items jsonb:='[]'; refs jsonb:='{}';
    p jsonb; q jsonb; agreed jsonb; req uuid:=gen_random_uuid(); sibling_req uuid:=gen_random_uuid();
    op uuid:=gen_random_uuid(); resolved_op uuid:=gen_random_uuid(); receipt jsonb; step jsonb;
    child uuid; rid uuid; i integer; rev text; errand uuid:=gen_random_uuid(); move uuid:=gen_random_uuid();
begin
    insert into auth.users(id) values(patrick),(alexis),(morgan),(outsider);
    insert into tw_private.pilot_organizers(user_id) values(patrick);
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    family:=public.create_family('Handoff test','America/Chicago','Patrick');
    invite:=public.issue_invite(family,'parent');
    perform set_config('request.jwt.claim.sub',alexis::text,true);
    join_id:=(public.claim_invite(invite,'Alexis')->>'id')::uuid;
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    perform public.decide_invite(join_id,true);
    invite:=public.issue_invite(family,'viewer');
    perform set_config('request.jwt.claim.sub',morgan::text,true);
    join_id:=(public.claim_invite(invite,'Morgan')->>'id')::uuid;
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    perform public.decide_invite(join_id,true);

    -- A one-block turn every Friday gives Nov 26 to Alexis and Nov 27 to Patrick.
    cycle:=jsonb_build_object('pattern','Alternating weeks','anchor','2026-11-20','zoneID','America/Chicago',
        'parentA',alexis,'parentB',patrick,'startsWithA',true,'alternateChoiceA',true,'blocks','[]'::jsonb,
        'handoffMinute',540,'handoffLocation','Alexis’s home');
    for i in 1..4 loop
        child:=ids[i]; rid:=gen_random_uuid();
        perform public.put_record(family,child,'child',jsonb_build_object('name',child_names[i]),'{}',0,gen_random_uuid());
        terms:=jsonb_build_object('type','cycle','status','pending','proposer',patrick,'baseRevision','0',
            'child',child,'start','2026-11-20','cycle',cycle::text);
        items:=items || jsonb_build_array(jsonb_build_object('id',rid,'payload',terms,'expectedRevision',0));
        refs:=refs || jsonb_build_object(child::text,rid::text);
    end loop;
    perform public.submit_custody_setup(family,gen_random_uuid(),ids,items,true);
    perform set_config('request.jwt.claim.sub',alexis::text,true);
    foreach child in array ids loop
        rid:=(refs->>child::text)::uuid;
        select payload,revision into terms,i from tw_private.records where id=rid;
        receipt:=public.put_record(family,rid,'proposal',terms || '{"status":"approved"}','{}',i,gen_random_uuid());
        perform pg_temp.check_handoff(receipt ? 'custody_setup_id','missing original setup identity');
        perform pg_temp.check_handoff(tw_private.approved_overnight(family,child,'2026-11-26')=alexis
            and tw_private.approved_overnight(family,child,'2026-11-27')=patrick,'fixture overnight direction');
    end loop;

    perform set_config('request.jwt.claim.sub',patrick::text,true);
    p:=jsonb_build_object('type','handoff','proposer',patrick,'baseRevision','4','status','pending',
        'direction','pickup','occurrenceDate','2026-11-27','currentDate','2026-11-27','handoffZone','America/Chicago',
        'occurrenceRefs',(refs - array[ids[3]::text,ids[4]::text])::text,'childIDs',to_jsonb(ids[1:2])::text,'child',ids[1],
        'currentActor',patrick,'currentMinute','540','currentLocation','Alexis’s home','source',alexis,'destination',patrick,
        'start','2026-11-27','pickupMinute','600','replacement',patrick,'location','School entrance');
    begin
        perform public.put_record(family,req,'proposal',p || '{"start":"2026-11-28"}','{}',0,op);
        raise exception 'Friday overnight conflict accepted' using errcode='P0002';
    exception when serialization_failure then null; end;
    begin
        perform public.put_record(family,req,'proposal',p || jsonb_build_object('replacement',outsider),'{}',0,op);
        raise exception 'Unrelated adult accepted' using errcode='P0002';
    exception when raise_exception then null; end;
    begin
        perform public.put_record(family,req,'proposal',p || '{"currentMinute":"525"}','{}',0,op);
        raise exception 'Incorrect original accepted' using errcode='P0002';
    exception when serialization_failure then null; end;
    receipt:=public.put_record(family,req,'proposal',p,'{}',0,op);
    perform pg_temp.check_handoff(receipt=public.put_record(family,req,'proposal',p,'{}',0,op),'duplicate send');
    perform pg_temp.check_handoff(receipt->'payload'->>'recipient'=alexis::text,'wrong reviewer');
    begin
        perform public.put_record(family,gen_random_uuid(),'proposal',p,'{}',0,gen_random_uuid());
        raise exception 'Reserved child and occurrence reused' using errcode='P0002';
    exception when sqlstate 'PT409' then null; end;
    q:=p || jsonb_build_object('child',ids[3],'childIDs',to_jsonb(ids[3:4])::text,'occurrenceRefs',
                                (refs - array[ids[1]::text,ids[2]::text])::text);
    perform public.put_record(family,sibling_req,'proposal',q,'{}',0,gen_random_uuid());
    perform public.put_record(family,sibling_req,'proposal',q || '{"status":"withdrawn"}','{}',1,gen_random_uuid());
    foreach child in array ids loop
        agreed:=tw_private.agreed_handoff(family,child,'2026-11-27',(refs->>child::text)::uuid);
        perform pg_temp.check_handoff(agreed->>'currentMinute'='540' and agreed->>'currentLocation'='Alexis’s home','pending changed pickup');
    end loop;
    perform set_config('request.jwt.claim.sub',alexis::text,true);
    receipt:=public.put_record(family,req,'proposal',p || '{"status":"approved"}','{}',1,resolved_op);
    perform pg_temp.check_handoff(receipt=public.put_record(family,req,'proposal',p || '{"status":"approved"}','{}',1,resolved_op),'duplicate approval');
    for i in 1..4 loop
        child:=ids[i]; agreed:=tw_private.agreed_handoff(family,child,'2026-11-27',(refs->>child::text)::uuid);
        perform pg_temp.check_handoff(agreed->>'currentMinute'=case when i<=2 then '600' else '540' end
            and agreed->>'currentLocation'=case when i<=2 then 'School entrance' else 'Alexis’s home' end
            and agreed->>'source'=alexis::text and agreed->>'destination'=patrick::text,'accepted two-row subset');
        perform pg_temp.check_handoff(tw_private.approved_overnight(family,child,'2026-11-27')=patrick
            and tw_private.approved_overnight(family,child,'2026-12-04')=alexis,'altered overnight cycle');
    end loop;
    -- Record IDs identify the occurrence. New revisions cannot submit a stale snapshot.
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    begin
        perform public.put_record(family,gen_random_uuid(),'proposal',p || '{"baseRevision":"5"}','{}',0,gen_random_uuid());
        raise exception 'Stale occurrence accepted' using errcode='P0002';
    exception when serialization_failure then null; end;

    -- An independent, legacy school pickup may move; it does not move a custody transfer.
    step:=jsonb_build_object('type','pickup','proposer',patrick,'baseRevision','5','status','pending','start','2026-11-28',
        'child',ids[1],'replacement',patrick,'pickupMinute','720','location','School');
    perform public.put_record(family,errand,'proposal',step,'{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',alexis::text,true);
    perform public.put_record(family,errand,'proposal',step || '{"status":"approved"}','{}',1,gen_random_uuid());
    p:=(p - 'source') || jsonb_build_object('proposer',alexis,'baseRevision','6','childIDs',jsonb_build_array(ids[1])::text,
        'occurrenceRefs',jsonb_build_object(ids[1]::text,errand::text)::text,'currentLocation','School','currentMinute','720',
        'occurrenceDate','2026-11-28','currentDate','2026-11-28','start','2026-11-29','replacement',morgan);
    receipt:=public.put_record(family,move,'proposal',p,'{}',0,gen_random_uuid());
    perform pg_temp.check_handoff(receipt->'payload'->>'recipient'=patrick::text,'delegation changed reviewer');
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    perform public.put_record(family,move,'proposal',p || '{"status":"approved"}','{}',1,gen_random_uuid());
    agreed:=tw_private.agreed_handoff(family,ids[1],'2026-11-28',errand);
    perform pg_temp.check_handoff(agreed->>'currentDate'='2026-11-29' and agreed->>'currentActor'=morgan::text,'delegated move');

    -- Spring-forward gaps have no corresponding instant. A repeated fall
    -- hour remains a valid civil choice for the client's native time wheel.
    select schedule_revision::text into rev from tw_private.families where id=family;
    q:=p || jsonb_build_object('baseRevision',rev,'proposer',patrick,'currentDate',p->>'start',
        'currentMinute',p->>'pickupMinute','currentActor',p->>'replacement','currentLocation',p->>'location');
    begin
        perform public.put_record(family,gen_random_uuid(),'proposal',q || '{"start":"2027-03-14","pickupMinute":"150"}',
            '{}',0,gen_random_uuid());
        raise exception 'Accepted nonexistent handoff time' using errcode='P0002';
    exception when raise_exception then
        if sqlerrm not like 'This time does not occur%' then raise; end if;
    end;
    rid:=gen_random_uuid(); q:=q || '{"start":"2027-11-07","pickupMinute":"90"}';
    perform public.put_record(family,rid,'proposal',q,'{}',0,gen_random_uuid());
    perform public.put_record(family,rid,'proposal',q || '{"status":"withdrawn"}','{}',1,gen_random_uuid());

    -- Same setup, minute and location. The children on opposite physical
    -- transfers cannot be merged, and the sender need not be the driver.
    for i in 1..2 loop
        select schedule_revision::text into rev from tw_private.families where id=family;
        terms:=jsonb_build_object('type','exception','status','pending','proposer',patrick,'child',ids[i],
            'baseRevision',rev,'start','2026-12-09','end','2026-12-09','replacement',patrick);
        rid:=gen_random_uuid();
        perform set_config('request.jwt.claim.sub',patrick::text,true);
        perform public.put_record(family,rid,'proposal',terms,'{}',0,gen_random_uuid());
        perform set_config('request.jwt.claim.sub',alexis::text,true);
        perform public.put_record(family,rid,'proposal',terms || '{"status":"approved"}','{}',1,gen_random_uuid());
    end loop;
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    select schedule_revision::text into rev from tw_private.families where id=family;
    refs:='{}'; items:='[]';
    for i in 1..4 loop
        child:=ids[i]; rid:=gen_random_uuid();
        terms:=jsonb_build_object('type','cycle','status','pending','proposer',patrick,'baseRevision',rev,
            'child',child,'start','2026-12-10','cycle',
            (cycle || jsonb_build_object('anchor','2026-12-10','startsWithA',i<=2,'handlingParentID',patrick,
                'handoffLocation','Library'))::text);
        refs:=refs || jsonb_build_object(child::text,rid::text);
        items:=items || jsonb_build_array(jsonb_build_object('id',rid,'payload',terms,'expectedRevision',0));
    end loop;
    perform public.submit_custody_setup(family,gen_random_uuid(),ids,items,true);
    perform set_config('request.jwt.claim.sub',alexis::text,true);
    foreach child in array ids loop
        rid:=(refs->>child::text)::uuid;
        select payload,revision into terms,i from tw_private.records where id=rid;
        perform public.put_record(family,rid,'proposal',terms || '{"status":"approved"}','{}',i,gen_random_uuid());
    end loop;
    select schedule_revision::text into rev from tw_private.families where id=family;
    q:=p || jsonb_build_object('proposer',alexis,'baseRevision',rev,'direction','dropoff',
        'occurrenceDate','2026-12-10','currentDate','2026-12-10','start','2026-12-10','currentMinute','540',
        'currentLocation','Library','source',patrick,'destination',alexis,'currentActor',patrick,
        'childIDs',to_jsonb(ids[1:2])::text,'occurrenceRefs',(refs-array[ids[3]::text,ids[4]::text])::text);
    rid:=gen_random_uuid();
    begin
        perform public.put_record(family,rid,'proposal',q || jsonb_build_object('childIDs',to_jsonb(ids)::text,
            'occurrenceRefs',refs::text),'{}',0,gen_random_uuid());
        raise exception 'Merged opposite directions' using errcode='P0002';
    exception when serialization_failure then null; end;
    perform public.put_record(family,rid,'proposal',q,'{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    perform public.put_record(family,rid,'proposal',q || '{"status":"approved"}','{}',1,gen_random_uuid());
    for i in 1..4 loop
        child:=ids[i]; agreed:=tw_private.agreed_handoff(family,child,'2026-12-10',(refs->>child::text)::uuid);
        perform pg_temp.check_handoff(agreed->>'direction'=case when i<=2 then 'dropoff' else 'pickup' end
            and agreed->>'currentActor'=case when i<=2 then morgan::text else patrick::text end
            and agreed->>'destination'=case when i<=2 then alexis::text else patrick::text end,'opposite transfers or delegation');
    end loop;

    -- Older schedules store an independent approved rotation for every child.
    -- December 16 is a single effective transfer despite four original rule IDs.
    refs:='{}';
    cycle:=cycle || jsonb_build_object('pattern','2–2–3','anchor','2026-11-30',
        'parentA',patrick,'parentB',alexis,'startsWithA',true,'startsAtFirstBlock',true,'handoffLocation','Library');
    foreach child in array ids loop
        select schedule_revision::text into rev from tw_private.families where id=family;
        rid:=gen_random_uuid();
        terms:=jsonb_build_object('type','cycle','status','pending','proposer',patrick,'baseRevision',rev,
            'child',child,'start','2026-11-30','cycle',cycle::text);
        perform set_config('request.jwt.claim.sub',patrick::text,true);
        perform public.put_record(family,rid,'proposal',terms,'{}',0,gen_random_uuid());
        perform set_config('request.jwt.claim.sub',alexis::text,true);
        perform public.put_record(family,rid,'proposal',terms || '{"status":"approved"}','{}',1,gen_random_uuid());
        refs:=refs || jsonb_build_object(child::text,rid::text);
    end loop;
    select schedule_revision::text into rev from tw_private.families where id=family;
    p:=jsonb_build_object('type','handoff','status','pending','baseRevision',rev,'proposer',patrick,
        'direction','pickup','occurrenceDate','2026-12-16','currentDate','2026-12-16','handoffZone','America/Chicago',
        'child',ids[1],'childIDs',to_jsonb(ids[1:2])::text,'occurrenceRefs',(refs-array[ids[3]::text,ids[4]::text])::text,
        'currentActor',alexis,'currentMinute','540','currentLocation','Library','source',patrick,'destination',alexis,
        'start','2026-12-16','pickupMinute','600','replacement',alexis,'location','Library');
    req:=gen_random_uuid();
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    begin
        perform public.put_record(family,req,'proposal',p || jsonb_build_object('occurrenceRefs',
            jsonb_build_object(ids[1]::text,refs->>ids[1]::text,ids[2]::text,refs->>ids[1]::text)::text),
            '{}',0,gen_random_uuid());
        raise exception 'Wrong second occurrence ref was accepted' using errcode='P0002';
    exception when serialization_failure then null; end;
    perform pg_temp.check_handoff(not exists(select 1 from tw_private.records where id=req),'partial joint proposal');
    perform public.put_record(family,req,'proposal',p,'{}',0,gen_random_uuid());
    for i in 1..4 loop
        child:=ids[i]; agreed:=tw_private.agreed_handoff(family,child,'2026-12-16',(refs->>child::text)::uuid);
        perform pg_temp.check_handoff(agreed->>'currentMinute'='540','pending December pickup changed');
    end loop;
    perform set_config('request.jwt.claim.sub',alexis::text,true);
    perform public.put_record(family,req,'proposal',p || '{"status":"approved"}','{}',1,gen_random_uuid());
    for i in 1..4 loop
        child:=ids[i]; agreed:=tw_private.agreed_handoff(family,child,'2026-12-16',(refs->>child::text)::uuid);
        perform pg_temp.check_handoff(agreed->>'currentMinute'=case when i<=2 then '600' else '540' end
            and agreed->>'source'=patrick::text and agreed->>'destination'=alexis::text,'December pickup subset');
    end loop;

    -- Two independently approved changes can converge at 10:00. One further
    -- request can then move children drawn from both of the original requests.
    select schedule_revision::text into rev from tw_private.families where id=family;
    step:=p || jsonb_build_object('baseRevision',rev,'child',ids[3],'childIDs',to_jsonb(ids[3:4])::text,
        'occurrenceRefs',(refs-array[ids[1]::text,ids[2]::text])::text);
    rid:=gen_random_uuid();
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    perform public.put_record(family,rid,'proposal',step,'{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',alexis::text,true);
    perform public.put_record(family,rid,'proposal',step || '{"status":"approved"}','{}',1,gen_random_uuid());
    select schedule_revision::text into rev from tw_private.families where id=family;
    step:=p || jsonb_build_object('baseRevision',rev,'currentMinute','600','pickupMinute','660',
        'child',ids[2],'childIDs',to_jsonb(ids[2:3])::text,'occurrenceRefs',(refs-array[ids[1]::text,ids[4]::text])::text);
    rid:=gen_random_uuid();
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    perform public.put_record(family,rid,'proposal',step,'{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',alexis::text,true);
    perform public.put_record(family,rid,'proposal',step || '{"status":"approved"}','{}',1,gen_random_uuid());
    for i in 1..4 loop
        child:=ids[i]; agreed:=tw_private.agreed_handoff(family,child,'2026-12-16',(refs->>child::text)::uuid);
        perform pg_temp.check_handoff(agreed->>'currentMinute'=case when i in (2,3) then '660' else '600' end,
            'converged occurrences retained original scope');
    end loop;
end $$;
rollback;
