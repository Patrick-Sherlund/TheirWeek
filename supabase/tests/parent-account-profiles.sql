begin;

do $$
declare
    google_parent uuid := gen_random_uuid();
    apple_parent uuid := gen_random_uuid();
    invited_parent uuid := gen_random_uuid();
    unnamed_parent uuid := gen_random_uuid();
    legacy_parent uuid := gen_random_uuid();
    legacy_family uuid := gen_random_uuid();
    family_count bigint := (select count(*) from tw_private.families);
begin
    insert into auth.users(id) values (google_parent), (apple_parent), (invited_parent), (unnamed_parent);

    perform set_config('request.jwt.claim.sub', google_parent::text, true);
    if public.resolve_parent_profile('Patrick','Lane') is distinct from '{"firstName":"Patrick","lastName":"Lane"}'::jsonb
       or public.update_parent_profile('Pat','') is distinct from '{"firstName":"Pat","lastName":""}'::jsonb
       or public.resolve_parent_profile('Patrick','Lane') is distinct from '{"firstName":"Pat","lastName":""}'::jsonb then
        raise exception 'Google initialization, subsequent edit, or repeated sign-in overwrote the saved profile';
    end if;

    perform set_config('request.jwt.claim.sub', apple_parent::text, true);
    if public.resolve_parent_profile('María José','') is distinct from '{"firstName":"María José","lastName":""}'::jsonb
       or public.resolve_parent_profile(null,null) is distinct from '{"firstName":"María José","lastName":""}'::jsonb then
        raise exception 'First-name-only Apple authorization did not survive a returning authorization without a name';
    end if;

    perform set_config('request.jwt.claim.sub', invited_parent::text, true);
    if public.resolve_parent_profile(null,'Sato') is distinct from '{"firstName":"","lastName":"Sato"}'::jsonb
       or public.resolve_parent_profile(null,null) is distinct from '{"firstName":"","lastName":"Sato"}'::jsonb
       or public.resolve_parent_profile('Ren','Sato') is distinct from '{"firstName":"Ren","lastName":"Sato"}'::jsonb then
        raise exception 'Missing first name or account-bound profile completion lost the structured surname';
    end if;

    perform set_config('request.jwt.claim.sub', unnamed_parent::text, true);
    perform set_config('request.jwt.claims',
       '{"email":"fixture@privaterelay.appleid.com","user_metadata":{"full_name":"Display Only","name":"Display Only"}}',true);
    if public.resolve_parent_profile(null,null) is distinct from '{"firstName":"","lastName":""}'::jsonb then
        raise exception 'A first-time Apple user inherited a name from another account, email, or display name';
    end if;

    perform set_config('request.jwt.claim.sub', google_parent::text, true);
    if public.resolve_parent_profile(null,null) is distinct from '{"firstName":"Pat","lastName":""}'::jsonb then
        raise exception 'Switching accounts changed the first parent’s saved profile';
    end if;
    if (select count(*) from tw_private.parent_profiles where user_id in (google_parent,apple_parent,invited_parent,unnamed_parent)) <> 4
       or (select count(*) from tw_private.families) <> family_count
       or exists(select from tw_private.members where user_id in (google_parent,apple_parent,invited_parent,unnamed_parent)) then
        raise exception 'Resolving a profile duplicated a profile or created a family or membership';
    end if;

    insert into auth.users(id) values (legacy_parent);
    insert into tw_private.families(id,name,time_zone) values (legacy_family,'Legacy household','UTC');
    insert into tw_private.members(family_id,user_id,role,display_name,first_name)
        values (legacy_family,legacy_parent,'parent','Existing household label','Pat'),
               (legacy_family,apple_parent,'parent','María José','María José');
    perform set_config('request.jwt.claim.sub', legacy_parent::text, true);
    if public.resolve_parent_profile('Patrick','Provider surname') is distinct from '{"firstName":"Pat","lastName":""}'::jsonb then
        raise exception 'An existing membership name was overwritten or its display label split into a surname';
    end if;
    perform public.update_parent_profile('Paddy','');
    if (select first_name from tw_private.members where family_id = legacy_family and user_id = legacy_parent) <> 'Paddy'
       or (select display_name from tw_private.members where family_id = legacy_family and user_id = apple_parent) <> 'María José'
       or (select name from tw_private.families where id = legacy_family) <> 'Legacy household' then
        raise exception 'Editing the parent profile changed the wrong person or group';
    end if;
end $$;

rollback;
