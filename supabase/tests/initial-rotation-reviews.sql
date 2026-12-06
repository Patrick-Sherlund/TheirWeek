-- Run after all migrations on a disposable database. Simulated members, no mail delivery.
begin;
do $test$
declare
    organizer uuid := gen_random_uuid(); recipient uuid := gen_random_uuid(); outsider uuid := gen_random_uuid();
    family uuid; children uuid[] := array[gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid()];
    child uuid; plan jsonb; plans jsonb; named_cycle jsonb;
    base date := '2026-11-28'; night date; pos integer; expected_owner uuid;
    rows jsonb; grouped jsonb; decision jsonb; revs jsonb; review uuid;
    old_request uuid:=gen_random_uuid(); other_request uuid; entry tw_private.records; exception_id uuid:=gen_random_uuid();
begin
    insert into auth.users(id) values(organizer),(recipient),(outsider);
    insert into tw_private.pilot_organizers values(organizer,false);
    perform set_config('request.jwt.claim.sub',organizer::text,true);
    perform public.resolve_parent_profile('Patrick',null);
    family:=public.ensure_onboarding_family(gen_random_uuid(),'America/Chicago');
    foreach child in array children loop
        perform public.put_record(family,child,'child',jsonb_build_object('name','Child '||array_position(children,child)),'{}',0,gen_random_uuid());
    end loop;
    plan:=jsonb_build_object('setupMode','same','cycle',jsonb_build_object(
        'pattern','2–2–3','zoneID','America/Chicago','anchor',base::text,'parentA',organizer,'parentB','co-parent',
        'startsWithA',true,'startsAtFirstBlock',true,'alternateChoiceA',true,'blocks','[]'::jsonb));
    plans:=jsonb_build_object(children[1],plan,children[2],plan,
        children[3],jsonb_set(plan,'{setupMode}','"separate"'),
        children[4],jsonb_set(plan,'{cycle,startsWithA}','false'));
    perform public.save_organizer_calendar(family,plans,'{}',false);
    if public.ensure_initial_rotation_reviews(family)<>'[]' then raise exception 'A solo organizer acquired a review'; end if;
    insert into tw_private.members(family_id,user_id,role,display_name,first_name) values(family,recipient,'parent','Alexis','Alexis');
    -- The old stay-level button already submitted one child. Its ID is retained.
    named_cycle:=jsonb_set(plan->'cycle','{parentB}',to_jsonb(recipient::text));
    perform public.put_record(family,old_request,'proposal',jsonb_build_object(
        'type','cycle','status','pending','proposer',organizer,'child',children[1],'cycle',named_cycle::text,
        'start',base::text,'baseRevision','0','title','2–2–3','custodySetupMode','same'),'{}',0,gen_random_uuid());
    rows:=public.ensure_initial_rotation_reviews(family);
    if jsonb_array_length(rows)<>4 or (select count(distinct value->>'initial_rotation_review_id') from jsonb_array_elements(rows))<>3 then
        raise exception 'Same siblings or distinct schedules were grouped incorrectly'; end if;
    select (value->>'initial_rotation_review_id')::uuid into strict review from jsonb_array_elements(rows) where value->>'id'=old_request::text;
    select jsonb_object_agg(value->>'id',value->'revision'), jsonb_agg(value) into revs,grouped
        from jsonb_array_elements(rows) where value->>'initial_rotation_review_id'=review::text;
    if jsonb_array_length(grouped)<>2 or exists(select 1 from jsonb_array_elements(grouped)
        where (value->'payload'->>'child')::uuid<>all(children[1:2]) or (value->'payload'->>'cycle')::jsonb<>named_cycle)
        then raise exception 'Expected both original children and the original rotation'; end if;
    if public.ensure_initial_rotation_reviews(family)<>rows or tw_private.approved_overnight(family,children[1],base) is not null then
        raise exception 'Discovery duplicated or approved the proposal'; end if;

    begin
        perform public.accept_initial_rotation_review(family,review,revs);
        raise exception 'Organizer accepted own proposal' using errcode='XX000';
    exception when insufficient_privilege then null; end;
    perform set_config('request.jwt.claim.sub',outsider::text,true);
    begin
        perform public.ensure_initial_rotation_reviews(family);
        raise exception 'Outsider discovered proposals' using errcode='XX000';
    exception when insufficient_privilege then null; end;
    perform set_config('request.jwt.claim.sub',recipient::text,true);
    if public.ensure_initial_rotation_reviews(family)<>rows then raise exception 'Reopening changed the review'; end if;
    select * into strict entry from tw_private.records where id=old_request;
    begin
        perform public.put_record(family,entry.id,'proposal',entry.payload||'{"status":"approved"}','{}',entry.revision,gen_random_uuid());
        raise exception 'Legacy path approved one sibling' using errcode='XX000';
    exception when insufficient_privilege then null; end;
    begin
        perform public.accept_initial_rotation_review(family,review,revs-old_request::text);
        raise exception 'Partial consent changed both children' using errcode='XX000';
    exception when serialization_failure then null; end;
    begin
        perform public.accept_initial_rotation_review(family,review,revs||jsonb_build_object(old_request,entry.revision+1));
        raise exception 'Stale consent changed both children' using errcode='XX000';
    exception when serialization_failure then null; end;

    -- Make the last sibling stale to exercise rollback after the first child succeeds.
    select (value->>'id')::uuid into other_request from jsonb_array_elements(grouped) order by value->>'id' desc limit 1;
    update tw_private.records set payload=jsonb_set(payload,'{baseRevision}','"7"') where id=other_request;
    begin
        perform public.accept_initial_rotation_review(family,review,revs);
        raise exception 'Stale terms accepted' using errcode='XX000';
    exception when serialization_failure or raise_exception then null; end;
    if exists(select 1 from tw_private.records where family_id=family and payload->>'status'='approved') or
       (select schedule_revision from tw_private.families where id=family)<>0 then raise exception 'Partial acceptance survived rollback'; end if;
    update tw_private.records set payload=jsonb_set(payload,'{baseRevision}','"0"') where id=other_request;

    decision:=public.accept_initial_rotation_review(family,review,revs);
    if jsonb_array_length(decision)<>2 or exists(select 1 from jsonb_array_elements(decision)
        where value->'payload'->>'status'<>'approved') or public.accept_initial_rotation_review(family,review,revs)<>decision then
        raise exception 'One acceptance or its retry changed the wrong children'; end if;
    if jsonb_array_length(public.ensure_initial_rotation_reviews(family))<>2 then raise exception 'Recreated an approved initial review'; end if;
    foreach child in array children[1:2] loop
        for pos in 0..180 loop
            expected_owner:=case when (pos%14) in (0,1,4,5,6,9,10) then organizer else recipient end;
            if tw_private.approved_overnight(family,child,base+pos) is distinct from expected_owner then
                raise exception 'Changed caregiver for child % night %', child,base+pos; end if;
        end loop;
    end loop;
    if tw_private.approved_overnight(family,children[3],base) is not null or tw_private.approved_overnight(family,children[4],base) is not null then
        raise exception 'Different schedule was approved too'; end if;
    -- A subsequent single-night change retains the recurring agreement on adjacent nights and the other child.
    night:=base+140;
    perform set_config('request.jwt.claim.sub',organizer::text,true);
    perform public.put_record(family,exception_id,'proposal',jsonb_build_object(
        'type','exception','child',children[1],'status','pending','start',night::text,'end',night::text,
        'replacement',recipient,'proposer',organizer,'baseRevision',(select schedule_revision::text from tw_private.families where id=family)),
        '{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',recipient::text,true);
    select * into strict entry from tw_private.records where id=exception_id;
    perform public.put_record(family,entry.id,'proposal',entry.payload || '{"status":"approved"}','{}',entry.revision,gen_random_uuid());
    if tw_private.approved_overnight(family,children[1],night) is distinct from recipient or
       tw_private.approved_overnight(family,children[1],night-1) is distinct from recipient or
       tw_private.approved_overnight(family,children[1],night+1) is distinct from organizer or
       tw_private.approved_overnight(family,children[2],night) is distinct from organizer then raise exception 'One-night change escaped its scope'; end if;
    perform set_config('request.jwt.claim.sub',organizer::text,true);
    if public.get_memberships()->0->'organizer_plans' is distinct from plans then raise exception 'Original private plans changed'; end if;
end $test$;
rollback;
