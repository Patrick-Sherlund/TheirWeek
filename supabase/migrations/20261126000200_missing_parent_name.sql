-- A legacy membership can identify its owner as "You" on both phones.
-- Name that existing membership without creating a new schedule participant.
create function public.set_missing_parent_name(p_family_id uuid, p_first_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    member tw_private.members := tw_private.parent(p_family_id);
    given text := trim(p_first_name);
begin
    if given is null or length(given) not between 1 and 100
       or lower(given) in ('you', 'me') or given ~ '[[:cntrl:]]' then
        raise exception 'Enter a first name of 100 characters or fewer';
    end if;
    select * into strict member from tw_private.members m
        where m.id = member.id and m.ended_at is null and m.role = 'parent' for update;
    if member.first_name is distinct from given then
        if lower(coalesce(trim(member.first_name), '')) not in ('', 'you', 'me')
           or lower((regexp_split_to_array(trim(member.display_name), '[[:space:]]+'))[1]) not in ('', 'you', 'me') then
            raise exception 'This parent already has a name';
        end if;
        update tw_private.members set first_name = given, display_name = given where id = member.id;
    end if;
    return (select to_jsonb(d) from tw_private.member_details d where d.member_id = member.id);
end $$;

revoke all on function public.set_missing_parent_name(uuid,text) from public, anon;
grant execute on function public.set_missing_parent_name(uuid,text) to authenticated;
