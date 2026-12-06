begin;
do $$
declare a uuid:=gen_random_uuid(); v uuid:=gen_random_uuid(); other uuid:=gen_random_uuid(); f uuid; invite text; req uuid; s jsonb; cut text; first_version text; last_page jsonb; i integer; updated jsonb;
begin
 insert into auth.users(id) values(a),(v),(other);insert into tw_private.pilot_organizers(user_id) values(a);
 perform set_config('request.jwt.claim.sub',a::text,true);f:=public.create_family('Paging','UTC','Parent');
 invite:=public.issue_invite(f,'viewer');
 perform set_config('request.jwt.claim.sub',v::text,true);req:=(public.claim_invite(invite,'Reader')->>'id')::uuid;
 perform set_config('request.jwt.claim.sub',a::text,true);perform public.decide_invite(req,true);
 for i in 1..20 loop
     perform public.put_record(f,gen_random_uuid(),'story',jsonb_build_object('status','published','caption',i::text),array[v],0,gen_random_uuid());
 end loop;
 perform set_config('request.jwt.claim.sub',v::text,true);
 s:=public.sync_family_window(f,null);first_version:=s->>'version';
 if jsonb_array_length(s->'records')<>20 or (s->'next')?'story' then raise exception '20 row boundary failed'; end if;
 if public.sync_family_window(f,first_version)<>jsonb_build_object('version',first_version) then raise exception 'Version should be unchanged'; end if;
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform public.put_record(f,gen_random_uuid(),'story','{"status":"published"}',array[v],0,gen_random_uuid());
 perform public.put_record(f,gen_random_uuid(),'story','{"status":"published","caption":"Private"}','{}',0,gen_random_uuid());
 perform set_config('request.jwt.claim.sub',v::text,true);
 updated:=public.read_history_page(f,'story','start',first_version);
 if updated?'records' or updated->>'version'=first_version then raise exception 'Stale cursor accepted'; end if;
 s:=public.sync_family_window(f,first_version);cut:=s->'next'->>'story';
 if cut is null or jsonb_array_length(s->'records')<>20 then raise exception 'Expected 21 row continuation'; end if;
 last_page:=public.read_history_page(f,'story',cut,s->>'version');
 if jsonb_array_length(last_page->'records')<>1 or last_page->>'next' is not null then raise exception 'Expected final one row'; end if;
 if exists(select 1 from jsonb_array_elements(s->'records') r where r->>'id'=last_page->'records'->0->>'id') then raise exception 'Duplicate boundary row'; end if;
 perform set_config('request.jwt.claim.sub',a::text,true); perform public.revoke_member(f,v);
 perform set_config('request.jwt.claim.sub',v::text,true);
 begin perform public.read_history_page(f,'story',cut,s->>'version'); raise exception 'Revoked read allowed'; exception when insufficient_privilege then null; end;
 perform set_config('request.jwt.claim.sub',other::text,true);
 begin perform public.sync_family_window(f,null); raise exception 'Unrelated read allowed'; exception when insufficient_privilege then null; end;
end $$;

-- Revoking and re-inviting an author must not change the recorded membership.
do $attribution$
declare owner_id uuid:=gen_random_uuid(); writer uuid:=gen_random_uuid(); family uuid;
    code text; request uuid; published jsonb; entry uuid:=gen_random_uuid();
begin
    insert into auth.users(id) values(owner_id),(writer);
    insert into tw_private.pilot_organizers(user_id) values(owner_id);
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    family := public.create_family('Attribution','UTC','Patrick');
    -- Older profiles can carry an account-relative display label and an actual first name.
    update tw_private.members set display_name='You', first_name='Patrick' where family_id=family and user_id=owner_id;
    published := public.put_record(family,gen_random_uuid(),'story','{"status":"published"}','{}',0,gen_random_uuid());
    if published->>'author_display_name' is distinct from 'Patrick' then raise exception 'Placeholder captured as original byline'; end if;
    code := public.issue_invite(family,'contributor');
    perform set_config('request.jwt.claim.sub',writer::text,true);
    request := (public.claim_invite(code,'Morgan Lee')->>'id')::uuid;
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    perform public.decide_invite(request,true);
    perform set_config('request.jwt.claim.sub',writer::text,true);
    perform public.put_record(family,entry,'story','{"status":"pending"}','{}',0,gen_random_uuid());
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    published := public.put_record(family,entry,'story','{"status":"published"}','{}',1,gen_random_uuid());
    if published->>'author_display_name' is distinct from 'Morgan Lee' or published->>'published_at' is null
        then raise exception 'Incorrect published story byline'; end if;
    update tw_private.members set display_name = 'Morgan Jones' where user_id = writer and family_id = family;
    select r into published from jsonb_array_elements(public.sync_family_window(family,null)->'records') r where r->>'id'=entry::text;
    if published->>'author_display_name' is distinct from 'Morgan Lee' then raise exception 'Rename changed original byline'; end if;
    perform public.revoke_member(family,writer);
    code := public.issue_invite(family,'viewer');
    perform set_config('request.jwt.claim.sub',writer::text,true);
    request := (public.claim_invite(code,'Morgan Jones')->>'id')::uuid;
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    perform public.decide_invite(request,true);
    select r into published from jsonb_array_elements(public.sync_family_window(family,null)->'records') r where r->>'id'=entry::text;
    if published->>'author_display_name' is distinct from 'Morgan Lee' then raise exception 'Original authorship changed'; end if;
end $attribution$;
rollback;
