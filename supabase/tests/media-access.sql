-- Use a disposable local Supabase database. Simulate actual storage gateway operations in the
-- helper predicate tests below; authenticated HTTP route checks remain a separate stack test.
begin;
create function pg_temp.act(uid uuid) returns void language plpgsql as $$begin
 perform set_config('request.jwt.claim.sub',uid::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',uid,'role','authenticated')::text,true);
end $$;
create function pg_temp.check_ok(ok boolean,n text) returns void language plpgsql as $$begin if ok is distinct from true then raise exception 'Failed: %',n; end if; end $$;
do $tests$
declare a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); v uuid:=gen_random_uuid(); stranger uuid:=gen_random_uuid(); f uuid; asset uuid:=gen_random_uuid(); story uuid:=gen_random_uuid(); code text; req uuid; paths text[]; path text; data jsonb; outbox_jobs jsonb; op uuid:=gen_random_uuid();
begin
 insert into auth.users(id) values(a),(b),(v),(stranger);
 insert into tw_private.pilot_organizers(user_id) values(a);
 perform pg_temp.act(a); f:=public.create_family('Restore fixture','America/Chicago','A');
 code:=public.issue_invite(f,'parent');
 perform pg_temp.act(b); req:=(public.claim_invite(code,'B')->>'id')::uuid;
 perform pg_temp.act(a); perform public.decide_invite(req,true);
 code:=public.issue_invite(f,'viewer');
 perform pg_temp.act(v); req:=(public.claim_invite(code,'Viewer')->>'id')::uuid;
 perform pg_temp.act(a); perform public.decide_invite(req,true);
 perform public.reserve_media(f,asset,1000); perform public.reserve_media(f,asset,1000);
 paths:=array[f::text||'/'||asset::text||'/thumb.jpg',f::text||'/'||asset::text||'/preview.jpg',f::text||'/'||asset::text||'/full.jpg'];
 foreach path in array paths loop
   perform pg_temp.check_ok(tw_private.can_upload(path) and not tw_private.can_download(path),'unpublished attachment');
 end loop;
 perform public.mark_media_ready(f,asset,a,999); perform public.mark_media_ready(f,asset,a,999);
 perform pg_temp.check_ok(not tw_private.can_upload(paths[1]),'immutable after finalization');
 data:=jsonb_build_object('assetID',asset,'status','published','caption','Sample');
 perform public.put_record(f,story,'story',data,array[v],0,op);
 perform pg_temp.act(v); foreach path in array paths loop perform pg_temp.check_ok(tw_private.can_download(path),'all three shared variants'); end loop;
 perform pg_temp.act(stranger); perform pg_temp.check_ok(not tw_private.can_download(paths[1]),'unrelated direct identifier');
 perform pg_temp.act(a); perform public.revoke_member(f,v);
 perform pg_temp.act(v); perform pg_temp.check_ok(not tw_private.can_download(paths[1]),'immediate media revocation');
 perform pg_temp.act(b); perform pg_temp.check_ok(tw_private.can_download(paths[2]),'co-parent access');
 perform public.delete_record(f,story,1,gen_random_uuid()); perform pg_temp.check_ok(not tw_private.can_download(paths[3]),'blob inaccessible during cleanup');
 perform pg_temp.check_ok((public.media_cleanup_jobs()->0->>'state')='deleting','physical cleanup pending');
 perform public.finish_media_cleanup(asset,'deleting');
 perform pg_temp.check_ok((select count(*)=0 from tw_private.assets where id=asset),'quota released only after cleanup');
 perform pg_temp.act(a);
 perform public.register_installation(gen_random_uuid(),repeat('a',64),'sandbox',true);
 perform public.begin_account_deletion(a);
 begin perform public.get_memberships(); raise exception 'Account should close immediately'; exception when insufficient_privilege then null; end;
 perform pg_temp.act(b); perform pg_temp.check_ok(jsonb_array_length(public.get_memberships())=1,'remaining parent unaffected');
 perform public.begin_account_deletion(b);
 perform pg_temp.check_ok(not exists(select 1 from tw_private.families where id=f),'last parent removes family');
 perform pg_temp.check_ok(has_function_privilege('authenticated','public.claim_push_jobs(uuid)','execute')=false,'no elevated user actions');
 perform pg_temp.check_ok(has_table_privilege('authenticated','tw_private.apple_credentials','select')=false,'credential isolation');
end $tests$;
rollback;
