-- An adult's account profile can exist before any family membership. An avatar-only
-- row and a row with just a suggested surname both still need a given name.
alter table tw_private.parent_profiles
    add column first_name text,
    add column last_name text,
    add constraint parent_profile_valid_name check (
        (first_name is null or (first_name = btrim(first_name) and first_name ~ '[^[:space:]]'))
        and (last_name is null or (last_name = btrim(last_name) and last_name ~ '[^[:space:]]'))
        and concat_ws(' ', first_name, last_name) !~ '[[:cntrl:]]'
        and char_length(concat_ws(' ', first_name, last_name)) <= 100
    );

create function public.resolve_parent_profile(p_first_name text, p_last_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    caller uuid := tw_private.actor();
    profile tw_private.parent_profiles;
    given text := nullif(btrim(p_first_name), '');
    surname text := nullif(btrim(p_last_name), '');
    member_given text;
begin
    select * into profile from tw_private.parent_profiles where user_id = caller;
    if profile.first_name is null then
        -- Older clients stored a structured first name on the membership. Their
        -- display name has no reliable surname boundary.
        select btrim(m.first_name) into member_given from tw_private.members m
        where m.user_id = caller and m.role = 'parent' and m.ended_at is null
          and tw_private.recorded_person_name(m.first_name) is not null
          and m.first_name !~ '[[:cntrl:]]'
        order by m.joined_at desc, m.id limit 1;
        if member_given is not null then
            given := member_given;
            surname := null;
        elsif given is null and surname is null then
            -- A restored session from an older build may already have separate
            -- provider claims. Email and display-name claims are never consulted.
            given := nullif(btrim(auth.jwt()->'user_metadata'->>'given_name'), '');
            surname := nullif(btrim(auth.jwt()->'user_metadata'->>'family_name'), '');
            if given is null and surname is null then surname := profile.last_name; end if;
        end if;
        if surname !~ '[^[:space:]]' or surname ~ '[[:cntrl:]]' or char_length(surname) > 100 then surname := null; end if;
        if given !~ '[^[:space:]]' or given ~ '[[:cntrl:]]'
           or char_length(concat_ws(' ', given, surname)) > 100 then given := null; end if;

        insert into tw_private.parent_profiles as p (user_id, first_name, last_name)
        values (caller, given, surname)
        on conflict (user_id) do update set
            first_name = excluded.first_name,
            last_name = case when excluded.first_name is null then coalesce(excluded.last_name,p.last_name) else excluded.last_name end
        where p.first_name is null
          and (excluded.first_name is not null or (excluded.last_name is not null and excluded.last_name is distinct from p.last_name));
        select * into strict profile from tw_private.parent_profiles where user_id = caller;
    end if;
    return jsonb_build_object('firstName', coalesce(profile.first_name,''), 'lastName',coalesce(profile.last_name,''));
end $$;

create function public.update_parent_profile(p_first_name text, p_last_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    caller uuid := tw_private.actor();
    given text := nullif(btrim(p_first_name),'');
    surname text := nullif(btrim(p_last_name),'');
    display text := concat_ws(' ', given, surname);
begin
    if given is null or given !~ '[^[:space:]]' or char_length(display) > 100 or display ~ '[[:cntrl:]]' then
        raise exception 'Enter a first name and use at most 100 characters.' using errcode = '22023';
    end if;
    update tw_private.parent_profiles set first_name = given, last_name = surname
    where user_id = caller and first_name is not null;
    if not found then raise exception 'Complete your parent profile first.' using errcode = '22023'; end if;
    update tw_private.members set first_name = given, display_name = display
    where user_id = caller and role = 'parent' and ended_at is null
      and (first_name,display_name) is distinct from (given,display);
    return jsonb_build_object('firstName',given,'lastName',coalesce(surname,''));
end $$;

revoke all on function public.resolve_parent_profile(text,text), public.update_parent_profile(text,text)
    from public, anon, authenticated;
grant execute on function public.resolve_parent_profile(text,text), public.update_parent_profile(text,text) to authenticated;
