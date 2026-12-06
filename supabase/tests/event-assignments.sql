-- Exercise the authenticated record APIs using a disposable family.
begin;
create function pg_temp.event_denied(statement text) returns void language plpgsql as $$
begin
    begin
        execute statement;
    exception when others then return;
    end;
    raise exception 'Invalid event operation succeeded: %', statement;
end $$;

do $$
declare
    parent_a uuid := gen_random_uuid();
    parent_b uuid := gen_random_uuid();
    viewer uuid := gen_random_uuid();
    stranger uuid := gen_random_uuid();
    fid uuid; other_family uuid;
    everett uuid := gen_random_uuid(); avery uuid := gen_random_uuid(); riley uuid := gen_random_uuid();
    outsider_child uuid := gen_random_uuid();
    eid uuid := gen_random_uuid(); operation uuid := gen_random_uuid();
    multi_id uuid := gen_random_uuid(); multi_data jsonb; multi_override jsonb;
    saved jsonb; edited jsonb; data jsonb; bad jsonb; future jsonb; version text;
begin
    insert into auth.users(id) values(parent_a),(parent_b),(viewer),(stranger);
    insert into tw_private.families(name,time_zone) values('Event family','America/Chicago') returning id into fid;
    insert into tw_private.families(name,time_zone) values('Other family','UTC') returning id into other_family;
    insert into tw_private.members(family_id,user_id,role,display_name) values
        (fid,parent_a,'parent','A'),(fid,parent_b,'parent','B'),(fid,viewer,'viewer','G'),(other_family,stranger,'parent','Other');
    perform set_config('request.jwt.claim.sub', stranger::text, true);
    perform public.put_record(other_family,outsider_child,'child','{"name":"Other"}','{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub', parent_a::text, true);
    perform public.put_record(fid,everett,'child','{"name":"Everett"}','{}',0,gen_random_uuid());
    perform public.put_record(fid,avery,'child','{"name":"Avery"}','{}',0,gen_random_uuid());
    perform public.put_record(fid,riley,'child','{"name":"Riley"}','{}',0,gen_random_uuid());
    data := jsonb_build_object('title','School assembly','date','2026-11-04','allDay','false','minute','900',
        'endMinute','960','category','school','repeat','none','child',everett::text,
        'childIDs',jsonb_build_array(everett,avery)::text,'location','Auditorium','responsibleAdultID',viewer::text,'responsibleAdultName','Taylor');
    saved := public.put_record(fid,eid,'event',data,'{}',0,operation);
    if public.put_record(fid,eid,'event',data,'{}',0,operation) <> saved
       or saved->>'revision' <> '1' or saved->'payload' <> data then
        raise exception 'Event save did not round trip or replay identically';
    end if;
    version := public.sync_family_window(fid,null)->>'version';
    perform set_config('request.jwt.claim.sub', parent_b::text, true);
    if (select count(*) from jsonb_array_elements(public.list_records(fid)) r where r->>'kind'='event' and r->>'id'=eid::text and r->'payload'=data) <> 1 then
        raise exception 'Second parent did not read the single shared event';
    end if;
    perform pg_temp.event_denied(format('select public.delete_record(%L,%L,1,gen_random_uuid())',fid,avery));
    perform set_config('request.jwt.claim.sub', viewer::text, true);
    if exists(select 1 from jsonb_array_elements(public.list_records(fid)) r where r->>'kind'='event') then
        raise exception 'Assigned viewer received access to parent calendar';
    end if;
    perform pg_temp.event_denied(format('select public.put_record(%L,%L,%L,%L,%L,1,gen_random_uuid())',fid,eid,'event',data,'{}'));
    perform set_config('request.jwt.claim.sub', parent_b::text, true);
    foreach bad in array array[
        data || jsonb_build_object('childIDs','[]'),
        data || jsonb_build_object('childIDs',jsonb_build_array(everett,everett)::text),
        data || jsonb_build_object('childIDs',jsonb_build_array(everett,outsider_child)::text),
        data || jsonb_build_object('child',riley),
        data || jsonb_build_object('responsibleAdultID',stranger::text),
        data || jsonb_build_object('endDate','2026-11-03'),
        data || jsonb_build_object('endMinute','900'),
        data || jsonb_build_object('title','    ')
    ] loop
        perform pg_temp.event_denied(format('select public.put_record(%L,%L,%L,%L,%L,1,gen_random_uuid())',fid,eid,'event',bad,'{}'));
    end loop;
    data := data || jsonb_build_object('child',avery::text,'childIDs',jsonb_build_array(avery)::text,
        'endDate','2026-11-05','endMinute','0','repeat','weekly');
    future := jsonb_build_object('title','Choir','date','2026-11-11','allDay',true,'weekly',true,
        'childIDs',jsonb_build_array(riley),'responsibleAdultID',parent_b::text,'responsibleAdultName','B');
    bad := data || jsonb_build_object('after.2026-11-11',(future || jsonb_build_object('childIDs',jsonb_build_array(outsider_child)))::text);
    perform pg_temp.event_denied(format('select public.put_record(%L,%L,%L,%L,%L,1,gen_random_uuid())',fid,eid,'event',bad,'{}'));
    data := data || jsonb_build_object('after.2026-11-11',future::text,
        'one.2026-11-18',(future || jsonb_build_object('date','2026-11-18','responsibleAdultID',viewer::text,'responsibleAdultName','Taylor'))::text);
    edited := public.put_record(fid,eid,'event',data,'{}',1,gen_random_uuid());
    if edited->>'id' <> saved->>'id' or edited->>'revision' <> '2'
       or (public.sync_family_window(fid,version)->>'version') = version then
        raise exception 'Edit failed to update the same event and invalidate the calendar cache';
    end if;
    perform pg_temp.event_denied(format('select public.delete_record(%L,%L,1,gen_random_uuid())',fid,riley));
    perform pg_temp.event_denied(format('select public.put_record(%L,%L,%L,%L,%L,1,gen_random_uuid())',fid,eid,'event',data,'{}'));
    perform public.delete_record(fid,everett,1,gen_random_uuid()); -- removed on edit
    -- A shared series remains one event when more than one adult is assigned.
    multi_data := jsonb_build_object('title','Practice','date','2026-11-04','repeat','weekly',
        'responsibleAdultIDs',jsonb_build_array(parent_a,viewer)::text);
    multi_override := jsonb_build_object('title','Practice','date','2026-11-11',
        'responsibleAdultIDs',jsonb_build_array(viewer,parent_a,parent_b));
    multi_data := multi_data || jsonb_build_object('after.2026-11-11',multi_override::text);
    saved := public.put_record(fid,multi_id,'event',multi_data,'{}',0,gen_random_uuid());
    if saved->'payload' <> multi_data or saved->>'revision' <> '1' then
        raise exception 'Multiple event responsibilities did not round trip';
    end if;
    perform set_config('request.jwt.claim.sub',parent_a::text,true);
    if (select count(*) from jsonb_array_elements(public.list_records(fid)) r where r->>'id'=multi_id::text and r->'payload'=multi_data) <> 1 then
        raise exception 'Other parent did not see the same multi-adult event';
    end if;
    foreach bad in array array[
        multi_data || jsonb_build_object('responsibleAdultIDs',jsonb_build_array(parent_a,stranger)::text),
        multi_data || jsonb_build_object('responsibleAdultIDs',jsonb_build_array(parent_a,parent_a)::text),
        multi_data || jsonb_build_object('responsibleAdultID',parent_a),
        multi_data || jsonb_build_object('responsibleAdultIDs','not an array'),
        multi_data || jsonb_build_object('one.2026-11-18',(multi_override || jsonb_build_object('responsibleAdultIDs',jsonb_build_array(viewer,stranger)))::text)
    ] loop
        perform pg_temp.event_denied(format('select public.put_record(%L,%L,%L,%L,%L,1,gen_random_uuid())',fid,multi_id,'event',bad,'{}'));
    end loop;
    perform set_config('request.jwt.claim.sub',parent_b::text,true);
    perform public.begin_account_deletion(viewer);
    select r into edited from jsonb_array_elements(public.list_records(fid)) r where r->>'id' = eid::text;
    if edited->>'revision' <> '3' or strpos(edited::text, viewer::text) > 0 or strpos(edited::text, 'Taylor') > 0 or
       ((edited->'payload'->>'after.2026-11-11')::jsonb)->>'responsibleAdultName' <> 'B' or
       ((edited->'payload'->>'after.2026-11-11')::jsonb)->>'responsibleAdultID' <> parent_b::text then
        raise exception 'Account deletion did not clear just the departing adult from the retained event and occurrence';
    end if;
    perform public.delete_record(fid,eid,3,gen_random_uuid());
    select r into edited from jsonb_array_elements(public.list_records(fid)) r where r->>'id'=multi_id::text;
    if edited->>'revision' is distinct from '2' or strpos(edited::text,viewer::text) > 0
       or edited->'payload'->>'responsibleAdultID' is distinct from parent_a::text
       or ((edited->'payload'->>'after.2026-11-11')::jsonb)->'responsibleAdultIDs' is distinct from jsonb_build_array(parent_a,parent_b) then
        raise exception 'Removing one adult lost another assignment';
    end if;
    perform public.delete_record(fid,multi_id,2,gen_random_uuid());
    -- Existing single-child and family-wide format remains readable and writable.
    perform public.put_record(fid,gen_random_uuid(),'event',jsonb_build_object('date','2026-11-25','endDate','2026-11-27','title','School break','category','closure','child',avery::text),'{}',0,gen_random_uuid());
    perform public.put_record(fid,gen_random_uuid(),'event','{"date":"2026-11-27","title":"Family event","child":""}','{}',0,gen_random_uuid());
end $$;
rollback;
