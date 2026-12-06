-- Account closure is immediate even while Auth/provider deletion is being retried by the worker.
create or replace function tw_private.actor() returns uuid language plpgsql stable set search_path='' as $$
declare caller uuid:=auth.uid();
begin
 if caller is null or not exists(select 1 from auth.users where id=caller) or exists(select 1 from tw_private.deletion_jobs where user_id=caller) then raise exception 'Sign in required' using errcode='42501';end if;
 return caller;
end $$;
-- Enforce referential integrity for the flexible client payload. An individually deleted child cannot
-- silently orphan an agreed schedule, meal or school record. Whole-family account cleanup is separate.
create function tw_private.prevent_orphan_children() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if old.kind='child' and exists(select 1 from tw_private.families where id=old.family_id) and
  exists(select 1 from tw_private.records r where r.family_id=old.family_id and r.id<>old.id and (
   (r.kind in ('proposal','event') and r.payload->>'child'=old.id::text) or
   (r.kind in ('focus','school') and r.payload->>'childID'=old.id::text) or
   (r.kind='meal' and (r.payload->>'childIDs')::jsonb ? old.id::text))) then raise exception 'This child has family history';end if;
 return old;
end $$;
create trigger preserve_child_history before delete on tw_private.records for each row execute function tw_private.prevent_orphan_children();
revoke all on function tw_private.actor(),tw_private.prevent_orphan_children() from public,anon,authenticated;
