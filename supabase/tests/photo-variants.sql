-- Rollback-only fixture. Extra mock object rows prove stale physical keys are denied by the real Storage row policy.
begin;
create function pg_temp.check_photo(boolean,text) returns void language plpgsql as $$
begin if $1 is distinct from true then raise exception 'Failed: %',$2; end if; end $$;
do $fixture$
declare
    a uuid:=gen_random_uuid(); guest uuid:=gen_random_uuid(); fid uuid; aid uuid:=gen_random_uuid(); sid uuid:=gen_random_uuid();
    bad jsonb; rejected boolean; wire jsonb; code text; req uuid; prefix text;
    single_file jsonb:='{"thumb":"full","preview":"full","full":"full"}';
    legacy jsonb:='{"thumb":"thumb","preview":"preview","full":"full"}';
begin
    insert into auth.users(id) values(a),(guest);
    insert into tw_private.pilot_organizers(user_id) values(a);
    perform set_config('request.jwt.claim.sub',a::text,true);
    fid:=public.create_family('Photo variants','UTC','Parent');
    code:=public.issue_invite(fid,'viewer');
    perform set_config('request.jwt.claim.sub',guest::text,true);
    req:=(public.claim_invite(code,'Viewer')->>'id')::uuid;
    perform set_config('request.jwt.claim.sub',a::text,true);
    perform public.decide_invite(req,true);
    perform public.reserve_media(fid,aid,300);
    perform pg_temp.check_photo((select variants=legacy from tw_private.assets where id=aid),'legacy identity default');
    foreach bad in array array['[]','{}','{"thumb":"full","preview":"full","full":"thumb"}',
      '{"thumb":"full","preview":"full","full":"../../other"}','{"thumb":"full","preview":"full","full":"full","x":"full"}',
      '{"thumb":null,"preview":"full","full":"full"}']::jsonb[] loop
        perform pg_temp.check_photo(not tw_private.valid_photo_variants(bad),'reject invalid plan');
    end loop;
    perform public.prepare_media_finalize(fid,aid,single_file);
    perform public.prepare_media_finalize(fid,aid,single_file);
    begin perform public.prepare_media_finalize(fid,aid,legacy); exception when raise_exception then
        perform pg_temp.check_photo(sqlerrm='Upload rendition plan changed','conflicting plan blocked'); rejected:=true; end;
    perform pg_temp.check_photo(rejected,'changing a locked plan must fail');
    rejected:=false;
    begin perform public.mark_media_ready(fid,aid,a,180,legacy); exception when raise_exception then rejected:=true; end;
    perform pg_temp.check_photo(rejected,'publishing a different manifest denied');
    perform public.mark_media_ready(fid,aid,a,180,single_file);
    perform public.mark_media_ready(fid,aid,a,180,single_file);
    perform pg_temp.check_photo((select variants=single_file and actual_bytes=180 and state='ready' from tw_private.assets where id=aid),'atomic verified map and physical bytes');
    perform pg_temp.check_photo(not has_function_privilege('authenticated','public.mark_media_ready(uuid,uuid,uuid,bigint,jsonb)','execute'),'only trusted finalizer publishes');
    wire:=public.put_record(fid,sid,'story',jsonb_build_object('status','published','assetID',aid,'variants','untrusted caption-field value'),array[guest],0,gen_random_uuid());
    perform pg_temp.check_photo(wire->'variants'=single_file and wire->'payload'->>'variants'='untrusted caption-field value','record returns verified server manifest');
    prefix:=fid::text||'/'||aid::text||'/';
    insert into storage.objects(bucket_id,name) select 'family-media',prefix||v||'.jpg' from unnest(array['thumb','preview','full']) v;
    perform set_config('photo.story',sid::text,true); perform set_config('photo.family',fid::text,true); perform set_config('photo.asset',aid::text,true);
    perform set_config('photo.viewer',guest::text,true); perform set_config('photo.parent',a::text,true);
    perform set_config('photo.prefix',prefix,true);
end $fixture$;
set local role authenticated;
do $reads$
declare fid uuid:=current_setting('photo.family')::uuid; guest uuid:=current_setting('photo.viewer')::uuid;
    variants jsonb:='{"thumb":"full","preview":"full","full":"full"}'; prefix text:=current_setting('photo.prefix'); method text; names text[];
begin
    perform set_config('request.jwt.claim.sub',guest::text,true);
    perform pg_temp.check_photo(public.sync_family_window(fid,'')->'records'->0->'variants'=variants,'authorized guest snapshot returns alias map');
    foreach method in array array['storage.object.get_authenticated','storage.object.sign','storage.object.sign_many','storage.object.list'] loop
        perform set_config('storage.operation',method,true);
        select coalesce(array_agg(name),'{}') into names from storage.objects where bucket_id='family-media' and name like prefix||'%';
        perform pg_temp.check_photo(names=case when method='storage.object.get_authenticated' then array[prefix||'full.jpg'] else '{}'::text[] end,'only mapped physical file accessible on authorized GET');
    end loop;
    perform set_config('request.jwt.claim.sub',current_setting('photo.parent'),true);
    perform public.revoke_member(fid,guest);
    perform set_config('request.jwt.claim.sub',guest::text,true);
    perform set_config('storage.operation','storage.object.get_authenticated',true);
    perform pg_temp.check_photo(not exists(select from storage.objects where bucket_id='family-media' and name like prefix||'%'),'revoked viewer cannot download shared physical rendition');
    perform set_config('request.jwt.claim.sub',current_setting('photo.parent'),true);
    perform public.delete_record(fid,current_setting('photo.story')::uuid,1,gen_random_uuid());
    perform pg_temp.check_photo(not exists(select from storage.objects where bucket_id='family-media' and name like prefix||'%'),'removed story revokes the parent physical object read immediately');
end $reads$;
reset role;
do $cleanup$
declare aid uuid:=current_setting('photo.asset')::uuid;
begin
    perform pg_temp.check_photo(exists(select 1 from jsonb_array_elements(public.media_cleanup_jobs()) j
        where j->>'id'=aid::text and j->>'state'='deleting'),'aliased asset still reaches the physical deletion job');
    perform public.finish_media_cleanup(aid,'deleting');
    perform pg_temp.check_photo(not exists(select 1 from tw_private.assets where id=aid),'deleted alias manifest retires with the reservation');
end $cleanup$;
rollback;
