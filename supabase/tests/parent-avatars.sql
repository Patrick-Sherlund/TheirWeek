-- Execute against a migrated, disposable Supabase-compatible database.
begin;
do $$
declare patrick uuid := gen_random_uuid(); alexis uuid := gen_random_uuid(); outsider uuid := gen_random_uuid();
    viewer uuid := gen_random_uuid(); family uuid; other_family uuid; operation uuid := gen_random_uuid();
    competing uuid := gen_random_uuid();
    revision uuid; state jsonb; key text; stale_denied boolean:=false;
    patrick_version bigint; other_version bigint;
begin
    insert into auth.users(id) values (patrick),(alexis),(outsider),(viewer);
    insert into tw_private.pilot_organizers(user_id) values(patrick),(outsider);
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    family:=public.create_family('Family','America/Chicago','Patrick');
    insert into tw_private.members(family_id,user_id,role,display_name) values(family,alexis,'parent','Alexis'),(family,viewer,'viewer','Guest');
    perform set_config('request.jwt.claim.sub',outsider::text,true);
    other_family:=public.create_family('Other family','America/Chicago','Other parent');
    -- Joining the unrelated family as a guest must not expose a parent avatar there.
    insert into tw_private.members(family_id,user_id,role,display_name) values(other_family,alexis,'viewer','Alexis');
    select version into patrick_version from tw_private.mailbox_versions where user_id=patrick;
    select version into other_version from tw_private.mailbox_versions where user_id=outsider;
    state:=public.prepare_parent_avatar(alexis,family,operation,null,100,repeat('a',64));
    revision:=(state->>'avatar_revision')::uuid; key:=alexis::text||'/'||revision::text||'.jpg';
    insert into storage.objects(bucket_id,name) values('parent-avatars',key);
    perform set_config('request.jwt.claim.sub',patrick::text,true);
    if tw_private.can_read_avatar(key) then raise exception 'Unpublished photo visible'; end if;
    perform public.prepare_parent_avatar(alexis,family,competing,null,100,repeat('c',64));
    perform public.publish_parent_avatar(alexis,family,operation);
    if (public.prepare_parent_avatar(alexis,family,operation,null,100,repeat('a',64))->>'committed')::boolean is not true then
        raise exception 'Lost response retry failed'; end if;
    perform public.publish_parent_avatar(alexis,family,operation);
    begin perform public.publish_parent_avatar(alexis,family,competing);
    exception when raise_exception then stale_denied:=true; end;
    if not stale_denied then raise exception 'Stale concurrent photo replaced current photo'; end if;
    if (select version from tw_private.mailbox_versions where user_id=patrick) <> patrick_version+1
        or (select version from tw_private.mailbox_versions where user_id=outsider)<>other_version then
        raise exception 'Wrong invalidation audience or duplicate invalidation'; end if;
    if not public.family_members(family) @> jsonb_build_array(jsonb_build_object('user_id',alexis,'has_avatar',true,'avatar_revision',revision))
        or not public.family_members(family) @> jsonb_build_array(jsonb_build_object('user_id',patrick,'has_avatar',false))
        then raise exception 'Wrong stable identity or photo metadata'; end if;
    perform set_config('test.avatar_user',alexis::text,true);
    perform set_config('test.avatar_parent',patrick::text,true);
    perform set_config('test.avatar_guest',viewer::text,true);
    perform set_config('test.avatar_outsider',outsider::text,true);
    perform set_config('test.avatar_key',key,true);
    perform set_config('test.avatar_family',family::text,true);
    perform set_config('test.avatar_revision',revision::text,true);
end $$;
set local role authenticated;
do $$
declare actor text; operation text; n integer; attempted boolean:=false; owner uuid:=current_setting('test.avatar_user')::uuid;
    key text:=current_setting('test.avatar_key'); family uuid:=current_setting('test.avatar_family')::uuid;
begin
    foreach actor in array array['user','parent','guest','outsider'] loop
        perform set_config('request.jwt.claim.sub',current_setting('test.avatar_'||actor),true);
        foreach operation in array array['storage.object.get_authenticated','storage.object.sign','storage.object.sign_many','storage.object.list','storage.object.list_v2',''] loop
            perform set_config('storage.operation',operation,true);
            select count(*) into n from storage.objects where bucket_id='parent-avatars' and name=key;
            if n<>(case when actor in ('user','parent') and operation='storage.object.get_authenticated' then 1 else 0 end) then
                raise exception 'Unexpected access for % %',actor,operation; end if;
        end loop;
    end loop;
    perform set_config('request.jwt.claim.sub',current_setting('test.avatar_parent'),true);
    begin perform public.prepare_parent_avatar(owner,family,gen_random_uuid(),null,1,repeat('b',64));
    exception when insufficient_privilege then attempted:=true; end;
    if not attempted then raise exception 'Client can write another user avatar'; end if;
    attempted:=false;
    begin insert into storage.objects(bucket_id,name) values('parent-avatars',gen_random_uuid()::text||'.jpg');
    exception when insufficient_privilege then attempted:=true; end;
    if not attempted then raise exception 'Client wrote private bucket'; end if;
end $$;
reset role;
do $$
declare owner uuid:=current_setting('test.avatar_user')::uuid; family uuid:=current_setting('test.avatar_family')::uuid;
    old_revision uuid:=current_setting('test.avatar_revision')::uuid; old_key text:=current_setting('test.avatar_key');
    replacement uuid:=gen_random_uuid(); removal uuid:=gen_random_uuid(); stale uuid:=gen_random_uuid(); rev uuid; key text;
    blocked boolean:=false; delete_revision uuid; op uuid; denied boolean:=false;
begin
    perform set_config('request.jwt.claim.sub',current_setting('test.avatar_parent'),true);
    rev:=(public.prepare_parent_avatar(owner,family,replacement,old_revision,80,repeat('b',64))->>'avatar_revision')::uuid;
    key:=owner::text||'/'||rev::text||'.jpg';
    if not tw_private.can_read_avatar(old_key) or tw_private.can_read_avatar(key) then raise exception 'Replacement published prematurely'; end if;
    begin perform public.prepare_parent_avatar(owner,family,replacement,old_revision,80,repeat('d',64)); exception when raise_exception then denied:=true; end;
    if not denied then raise exception 'Different photo accepted on same operation'; end if;
    perform public.publish_parent_avatar(owner,family,replacement);
    if tw_private.can_read_avatar(old_key) or not tw_private.can_read_avatar(key) then raise exception 'Old key retained access after replacement'; end if;
    delete_revision:=(public.prepare_parent_avatar(owner,family,removal,rev,0,null)->>'avatar_revision')::uuid;
    perform public.publish_parent_avatar(owner,family,removal);
    if tw_private.can_read_avatar(key) or not public.family_members(family) @> jsonb_build_array(jsonb_build_object('user_id',owner,'has_avatar',false,'avatar_revision',delete_revision))
        then raise exception 'Removal failed to revoke old revision'; end if;
    perform public.publish_parent_avatar(owner,family,removal);
    op:=gen_random_uuid();
    rev:=(public.prepare_parent_avatar(owner,family,op,delete_revision,80,repeat('e',64))->>'avatar_revision')::uuid;
    perform public.publish_parent_avatar(owner,family,op);
    key:=owner::text||'/'||rev::text||'.jpg';
    perform public.prepare_parent_avatar(owner,family,stale,rev,81,repeat('f',64));
    update tw_private.members set ended_at=now() where user_id=owner and family_id=family;
    if tw_private.can_read_avatar(key) then raise exception 'Ended membership kept photo visible'; end if;
    begin perform public.publish_parent_avatar(owner,family,stale); exception when insufficient_privilege then blocked:=true; end;
    if not blocked then raise exception 'Ended membership published photo'; end if;
    delete from auth.users where id=owner;
    if exists(select 1 from tw_private.parent_profiles where user_id=owner)
        or exists(select 1 from tw_private.avatar_operations where user_id=owner and state<>'retired') then
        raise exception 'Account deletion retained profile'; end if;
    update tw_private.avatar_operations set updated_at=now()-interval '2 hours' where user_id=owner;
    if not public.avatar_cleanup_jobs() @> jsonb_build_array(jsonb_build_object('revision',rev,'bytes',80))
        then raise exception 'Object missing from deletion queue'; end if;
    perform public.finish_avatar_cleanup(rev);
    if exists(select 1 from tw_private.avatar_operations where revision=rev) then raise exception 'Cleanup not acknowledged'; end if;
end $$;
-- Family photos and avatars compete for the same space. A full bucket must still allow removal.
do $$
declare owner uuid:=current_setting('test.avatar_parent')::uuid; family uuid:=current_setting('test.avatar_family')::uuid;
    used bigint; op uuid:=gen_random_uuid(); rev uuid; removal uuid:=gen_random_uuid(); denied boolean:=false;
begin
    perform set_config('request.jwt.claim.sub',owner::text,true);
    select coalesce(sum(coalesce(actual_bytes,budget) + case when staged_removed then 0 else 3*6291456 end),0)
        + (select coalesce(sum(bytes),0) from tw_private.avatar_operations) into used from tw_private.assets;
    update tw_private.capacity set byte_limit=used+3*6291456+100;
    perform public.prepare_parent_avatar(owner,family,op,null,96,repeat('a',64));
    rev:=(public.publish_parent_avatar(owner,family,op)->>'avatar_revision')::uuid;
    begin perform public.reserve_media(family,gen_random_uuid(),50);
    exception when raise_exception then denied:=sqlerrm='Media storage budget reached'; end;
    if not denied then raise exception 'Media reservation failed to charge avatars'; end if;
    update tw_private.capacity set byte_limit=used+96;
    denied:=false;
    begin perform public.prepare_parent_avatar(owner,family,gen_random_uuid(),rev,1,repeat('b',64));
    exception when raise_exception then denied:=sqlerrm='Media storage budget reached'; end;
    if not denied then raise exception 'Avatar reservation exceeded pilot capacity'; end if;
    perform public.prepare_parent_avatar(owner,family,removal,rev,0,null);
    if (public.publish_parent_avatar(owner,family,removal)->>'has_avatar')::boolean then raise exception 'Full storage blocked removal'; end if;
end $$;
rollback;
