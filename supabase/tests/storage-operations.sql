-- In the real Storage gateway these are the route-specific, transaction-local operation names.
-- Confirm the row policy on actual storage.objects as the authenticated role, including signing.
begin;
do $$
declare a uuid:='c0100000-0000-4000-8000-000000000001'; v uuid:='c0100000-0000-4000-8000-000000000002'; asset uuid:=gen_random_uuid(); f uuid; code text; req uuid; sid uuid:=gen_random_uuid();
begin
 insert into auth.users(id) values(a),(v);insert into tw_private.pilot_organizers(user_id) values(a);
 perform set_config('request.jwt.claim.sub',a::text,true);f:=public.create_family('Storage', 'UTC','Parent');
 code:=public.issue_invite(f,'viewer');perform set_config('request.jwt.claim.sub',v::text,true);
 req:=(public.claim_invite(code,'Viewer')->>'id')::uuid;perform set_config('request.jwt.claim.sub',a::text,true);perform public.decide_invite(req,true);
 perform public.reserve_media(f,asset,300);perform public.mark_media_ready(f,asset,a,300);
 perform public.put_record(f,sid,'story',jsonb_build_object('assetID',asset,'status','published'),array[v],0,gen_random_uuid());
 insert into storage.objects(bucket_id,name) select 'family-media',f::text||'/'||asset::text||'/'||variant||'.jpg' from unnest(array['thumb','preview','full']) as variant;
 perform set_config('theirweek.test_prefix',f::text||'/'||asset::text||'/%',true);
end $$;
set local role authenticated;
do $$
declare v uuid:='c0100000-0000-4000-8000-000000000002'; operation text; n integer;
begin
 perform set_config('request.jwt.claim.sub',v::text,true);
 foreach operation in array array['storage.object.get_authenticated','storage.object.sign','storage.object.sign_many','storage.object.list','storage.object.list_v2',''] loop
    perform set_config('storage.operation',operation,true);
    select count(*) into n from storage.objects where bucket_id='family-media' and name like current_setting('theirweek.test_prefix');
    if n<>(case when operation='storage.object.get_authenticated' then 3 else 0 end) then raise exception 'Unexpected visible storage rows for %: %',operation,n; end if;
 end loop;
end $$;
rollback;
