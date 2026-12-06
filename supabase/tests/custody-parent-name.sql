-- A legacy profile repair affects the caller's name on both devices.
begin;
do $$
declare
    actor uuid := gen_random_uuid();
    coparent uuid := gen_random_uuid();
    viewer uuid := gen_random_uuid();
    family uuid;
    participant uuid;
    profile jsonb;
begin
    insert into auth.users(id) values(actor),(coparent),(viewer);
    insert into tw_private.pilot_organizers(user_id) values(actor);
    perform set_config('request.jwt.claim.sub',actor::text,true);
    family := public.create_family('Naming fixture','America/Chicago','You');
    participant := (public.get_memberships()->0->>'member_id')::uuid;
    insert into tw_private.members(family_id,user_id,role,display_name)
        values(family,coparent,'parent','Alexis'),(family,viewer,'viewer','Reader');
    profile := public.set_missing_parent_name(family,' Patrick ');
    if (profile->>'member_id')::uuid <> participant or profile->>'first_name' <> 'Patrick'
       or (profile->>'user_id')::uuid <> actor then raise exception 'Participant changed'; end if;
    if public.set_missing_parent_name(family,'Patrick') <> profile then raise exception 'Retry changed profile'; end if;
    perform set_config('request.jwt.claim.sub',coparent::text,true);
    if not exists (select from jsonb_array_elements(public.family_members(family)) m
                   where m->>'user_id' = actor::text and m->>'display_name' = 'Patrick') then
        raise exception 'Co-parent cannot see repaired name';
    end if;
    begin
        perform public.set_missing_parent_name(family,'Name for a named caregiver');
        raise exception 'Overwrote an existing profile' using errcode = 'XX000';
    exception when raise_exception then null; end;
    perform set_config('request.jwt.claim.sub',viewer::text,true);
    begin
        perform public.set_missing_parent_name(family,'New');
        raise exception 'Viewer changed name' using errcode = 'XX000';
    exception when insufficient_privilege then null; end;
end $$;
rollback;
