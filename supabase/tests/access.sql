-- Run with psql -v ON_ERROR_STOP=1 against a DISPOSABLE local Supabase database. Leaves no fixtures.
begin;
insert into auth.users(id) values ('00000000-0000-4000-8000-000000000001'),('00000000-0000-4000-8000-000000000002'),('00000000-0000-4000-8000-000000000003'),('00000000-0000-4000-8000-000000000004'),('00000000-0000-4000-8000-000000000005');
insert into tw_private.pilot_organizers(user_id) values('00000000-0000-4000-8000-000000000001');
create function pg_temp.act(n integer) returns uuid language plpgsql as $$
declare uid uuid:=('00000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid;
begin perform set_config('request.jwt.claim.sub',uid::text,true); perform set_config('request.jwt.claims',jsonb_build_object('sub',uid,'role','authenticated')::text,true); return uid; end $$;
create function pg_temp.check_ok(ok boolean,n text) returns void language plpgsql as $$ begin if ok is distinct from true then raise exception 'Failed: %',n; end if; end $$;
create function pg_temp.denied(query text,n text) returns void language plpgsql as $$
begin
    begin execute query; exception when insufficient_privilege or raise_exception or serialization_failure or no_data_found then return; end;
    raise exception 'Expected denial: %',n;
end $$;
set local role authenticated;
do $tests$
declare parent_a uuid; parent_b uuid; guest uuid; creator uuid; f uuid; cid uuid:=gen_random_uuid(); pid uuid:=gen_random_uuid(); sid uuid:=gen_random_uuid(); asset uuid:=gen_random_uuid(); install uuid:=gen_random_uuid(); op uuid:=gen_random_uuid();
 invite text; interest jsonb; story jsonb; proposal jsonb; decision jsonb; alias_id uuid; key text;
 queued_id uuid:=gen_random_uuid(); queued_op uuid:=gen_random_uuid(); unsent_id uuid:=gen_random_uuid(); unsent_op uuid:=gen_random_uuid();
 original_audience jsonb; rejoined_audience jsonb; caption jsonb:='{"status":"published","caption":"Queued fixture"}';
begin
    parent_a:=pg_temp.act(1);
    perform public.register_installation(gen_random_uuid(),repeat('a',64),'sandbox',true);
    f:=public.create_family('Test family','America/Chicago','Parent A');
    perform pg_temp.check_ok(jsonb_array_length(public.get_memberships())=1,'organizer active');
    invite:=public.issue_invite(f,'parent');
    parent_b:=pg_temp.act(2);
    perform public.register_installation(gen_random_uuid(),repeat('b',64),'sandbox',true);
    interest:=public.claim_invite(invite,'Parent B');
    perform pg_temp.check_ok(interest->>'status'='pending','claim pending');
    perform pg_temp.denied(format('select public.list_records(%L)',f),'pending member has no data');
    perform pg_temp.act(1);
    perform public.decide_invite((interest->>'id')::uuid,true);
    perform pg_temp.denied(format('select public.issue_invite(%L,%L)',f,'parent'),'parent limit');
    invite:=public.issue_invite(f,'viewer');
    guest:=pg_temp.act(3);
    interest:=public.claim_invite(invite,'Viewer');
    perform pg_temp.act(1);
    perform public.decide_invite((interest->>'id')::uuid,true);
    invite:=public.issue_invite(f,'contributor');
    creator:=pg_temp.act(4);
    interest:=public.claim_invite(invite,'Contributor');
    perform pg_temp.act(1);
    perform public.decide_invite((interest->>'id')::uuid,true);
    perform public.put_record(f,cid,'child','{"name":"Example"}','{}',0,gen_random_uuid());
    proposal:=jsonb_build_object('proposer',parent_a,'type','exception','status','pending','baseRevision','0','child',cid,'start','2026-12-05','end','2026-12-06','replacement',parent_b);
    perform public.put_record(f,pid,'proposal',proposal,'{}',0,gen_random_uuid());
    decision:=proposal||'{"status":"approved"}';
    perform pg_temp.denied(format('select public.put_record(%L,%L,%L,%L,%L,1,gen_random_uuid())',f,pid,'proposal',decision,'{}'),'self approval');
    perform pg_temp.act(2);
    perform pg_temp.denied(format('select public.put_record(%L,%L,%L,%L,%L,1,gen_random_uuid())',f,pid,'proposal',decision||'{"note":"changed"}','{}'),'edited approval');
    perform public.put_record(f,pid,'proposal',decision,'{}',1,op);
    perform pg_temp.check_ok(public.put_record(f,pid,'proposal',decision,'{}',1,op)->>'revision'='2','retry is idempotent');
    perform set_config('theirweek.expected_family',f::text,true);
    perform set_config('theirweek.expected_proposal',pid::text,true);
    perform pg_temp.denied(format('select public.delete_record(%L,%L,2,gen_random_uuid())',f,pid),'decision history retained');
    perform pg_temp.check_ok(public.claim_calendar_writer(f,install,'icloud'),'first mirror owner');
    perform pg_temp.check_ok(not public.claim_calendar_writer(f,gen_random_uuid(),'icloud'),'exclusive mirror lease');
    perform public.release_calendar_writer(f,install,'icloud');
    perform pg_temp.act(4);
    story:=public.put_record(f,sid,'story','{"status":"pending","caption":"Sample"}','{}',0,gen_random_uuid());
    perform pg_temp.check_ok(jsonb_array_length(public.list_records(f))=1,'contributor sees draft only');
    perform pg_temp.denied(format('select public.put_record(%L,%L,%L,%L,%L,1,gen_random_uuid())',f,sid,'story','{"status":"published"}','{}'),'contributor cannot publish');
    perform public.reserve_media(f,asset,1000);
    key:=f::text||'/'||asset::text||'/thumb.jpg';
    perform pg_temp.check_ok(tw_private.can_upload(key),'uploader exact key');
    perform pg_temp.check_ok(not tw_private.can_upload(key||'.backup'),'arbitrary keys denied');
    perform pg_temp.act(3);
    perform pg_temp.check_ok(jsonb_array_length(public.list_records(f))=0,'viewer cannot see drafts or custody');
    perform pg_temp.denied(format('select public.family_members(%L)',f),'viewer cannot enumerate users');
    perform pg_temp.check_ok(not tw_private.can_upload(key),'other user cannot upload');
    perform pg_temp.denied('select public.mark_media_ready(null,null,null,1)','caller cannot finalize');
    perform pg_temp.act(1);
    story:=public.put_record(f,sid,'story','{"status":"published","caption":"Sample"}',array[guest],1,gen_random_uuid());
    perform pg_temp.act(3);
    perform pg_temp.check_ok(jsonb_array_length(public.list_records(f))=1,'audience granted');
    perform pg_temp.check_ok(public.list_records(f)->0->'recipients'='[]','guest cannot enumerate other recipients');
    perform pg_temp.act(2);
    story:=public.put_record(f,sid,'story',story->'payload','{}',2,gen_random_uuid());
    perform pg_temp.act(1);
    perform pg_temp.denied(format('select public.put_record(%L,%L,%L,%L,%L,3,gen_random_uuid())',f,sid,'story',story->'payload',array[guest]),'other parent exclusion wins');
    perform pg_temp.act(2);
    perform public.clear_story_exclusion(f,sid,guest);
    perform pg_temp.act(1);
    perform public.put_record(f,sid,'story',story->'payload',array[guest],3,gen_random_uuid());
    select jsonb_build_object(guest,x->>'member_id') into original_audience
        from jsonb_array_elements(public.family_members(f)) x where x->>'user_id'=guest::text;
    perform public.create_queued_story(f,queued_id,'story',caption,array[guest],0,queued_op,original_audience);
    perform public.revoke_member(f,guest);
    perform pg_temp.act(3);
    perform pg_temp.denied(format('select public.list_records(%L)',f),'removed member denied');
    perform pg_temp.act(1);
    invite:=public.issue_invite(f,'viewer');
    perform pg_temp.act(3); interest:=public.claim_invite(invite,'Viewer');
    perform pg_temp.act(1); perform public.decide_invite((interest->>'id')::uuid,true);
    perform pg_temp.act(3);
    perform pg_temp.check_ok(jsonb_array_length(public.list_records(f))=0,'rejoin cannot restore historic audience');
    perform pg_temp.act(1);
    story:=public.create_queued_story(f,queued_id,'story',caption,array[guest],0,queued_op,original_audience);
    perform pg_temp.check_ok(story->'recipients'='[]' and story->>'revision'='1','committed queued retry cannot grant the rejoined membership');
    begin
        perform public.create_queued_story(f,unsent_id,'story',caption,array[guest],0,unsent_op,original_audience);
        raise exception 'An unsent queued story with a stale membership was accepted';
    exception when sqlstate 'PT409' then
        perform pg_temp.check_ok(SQLERRM='Story audience changed. Review recipients before publishing.','audience error matches client contract');
    end;
    select jsonb_build_object(guest,x->>'member_id') into rejoined_audience
        from jsonb_array_elements(public.family_members(f)) x where x->>'user_id'=guest::text;
    perform pg_temp.check_ok(original_audience<>rejoined_audience,'same user receives a new membership after rejoin');
    perform public.create_queued_story(f,unsent_id,'story',caption,array[guest],0,unsent_op,rejoined_audience);
    perform pg_temp.act(3);
    perform pg_temp.check_ok(jsonb_array_length(public.list_records(f))=1 and public.list_records(f)->0->>'id'=unsent_id::text,'user sees only the newly selected membership post');
    perform pg_temp.act(5);
    perform pg_temp.denied(format('select public.list_records(%L)',f),'unrelated account denied');
    perform pg_temp.denied('select * from tw_private.members','direct table access denied');
end $tests$;
set local role service_role;
do $jobs$
declare jobs jsonb:=public.claim_push_jobs(gen_random_uuid()); ids text[]; expected_family text:=current_setting('theirweek.expected_family'); expected_proposal text:=current_setting('theirweek.expected_proposal');
begin
    select array_agg(j->'tokens'->0->>'token' order by j->'tokens'->0->>'token') into ids
    from jsonb_array_elements(jobs) j
    where j->>'family_id'=expected_family and j->>'record_id'=expected_proposal
        and jsonb_array_length(j->'tokens')=1 and j->'tokens'->0->>'environment'='sandbox';
    perform pg_temp.check_ok(ids=array[repeat('a',64),repeat('b',64)],'both parents receive the exact family and proposal routing IDs after proposal and approval');
end $jobs$;
rollback;
