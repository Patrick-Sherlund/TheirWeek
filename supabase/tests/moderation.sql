begin;
do $$
declare a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); f uuid; code text; req uuid; story uuid:=gen_random_uuid(); parent_req uuid; record jsonb;
begin
 insert into auth.users(id) values(a),(b); insert into tw_private.pilot_organizers(user_id) values(a);
 perform set_config('request.jwt.claim.sub',a::text,true);f:=public.create_family('Moderation','UTC','A');
 code:=public.issue_invite(f,'parent'); perform set_config('request.jwt.claim.sub',b::text,true);req:=(public.claim_invite(code,'B')->>'id')::uuid;
 perform set_config('request.jwt.claim.sub',a::text,true);perform public.decide_invite(req,true);
 record:=public.put_record(f,story,'story','{"status":"published"}','{}',0,gen_random_uuid());
 perform set_config('request.jwt.claim.sub',b::text,true);perform public.report_content(f,story,'Please review');
 perform public.block_member(f,a,true);
 if jsonb_array_length(public.list_records(f))<>0 or not public.list_blocks(f) ? a::text then raise exception 'Block did not hide story'; end if;
 perform public.block_member(f,a,false);
 if jsonb_array_length(public.list_records(f))<>1 then raise exception 'Unblocking failed';end if;
 perform public.leave_family(f);
 perform set_config('request.jwt.claim.sub',a::text,true);
 if public.parent_recovery_status(f)->>'status'<>'unavailable' then raise exception 'Pilot recovery should be unavailable';end if;
 update tw_private.release_settings set replacement_reviews=true;
 if public.parent_recovery_status(f)->>'status'<>'available' then raise exception 'Vacant seat missing';end if;
 parent_req:=public.request_parent_recovery(f);
 perform public.decide_parent_recovery(parent_req,true,'synthetic-operator','synthetic-case');
 if public.parent_recovery_status(f)->>'status'<>'approved' then raise exception 'Recovery approval failed';end if;
 code:=public.issue_invite(f,'parent');
 if code is null then raise exception 'Seat was not reopened'; end if;
 if has_function_privilege('authenticated','public.decide_parent_recovery(uuid,boolean,text,text)','execute') then raise exception 'Self-service operator access'; end if;
end $$;
rollback;
