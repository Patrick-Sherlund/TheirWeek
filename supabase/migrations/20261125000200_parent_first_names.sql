-- Keep the entered given name within the existing family membership and invitation.
-- Existing clients can still create or join using a display name alone.
alter table tw_private.members add column first_name text check (length(trim(first_name)) between 1 and 100);
alter table tw_private.invites add column first_name text check (length(trim(first_name)) between 1 and 100);

create or replace view tw_private.member_details as
    select m.family_id, m.user_id, m.id as member_id, m.role, m.display_name,
           f.name as family_name, f.time_zone, m.first_name
    from tw_private.members m join tw_private.families f on f.id = m.family_id
    where m.ended_at is null;

create function public.create_family(p_name text, p_time_zone text, p_first_name text, p_last_name text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
    given text := nullif(trim(p_first_name), '');
    family uuid;
begin
    if given is null then raise exception 'First name required'; end if;
    family := public.create_family(p_name, p_time_zone, concat_ws(' ', given, nullif(trim(p_last_name), '')));
    update tw_private.members set first_name = given
        where family_id = family and user_id = tw_private.actor() and ended_at is null;
    return family;
end $$;

create function public.claim_invite(p_code text, p_first_name text, p_last_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    given text := nullif(trim(p_first_name), '');
    display text;
    claim jsonb;
begin
    if given is not null then display := concat_ws(' ', given, nullif(trim(p_last_name), '')); end if;
    claim := public.claim_invite(p_code, display);
    update tw_private.invites set first_name = given
        where id = (claim->>'id')::uuid and claimed_by = tw_private.actor()
          and status = 'pending' and display_name = display and first_name is null;
    return claim;
end $$;

-- decide_invite inserts the membership and approves the invitation in one transaction.
create function tw_private.apply_invited_first_name()
returns trigger language plpgsql set search_path = '' as $$
begin
    update tw_private.members set first_name = new.first_name
        where family_id = new.family_id and user_id = new.claimed_by and ended_at is null;
    return new;
end $$;
create trigger apply_invited_first_name after update of status on tw_private.invites
    for each row when (old.status = 'pending' and new.status = 'approved' and new.first_name is not null)
    execute function tw_private.apply_invited_first_name();

revoke all on function public.create_family(text,text,text,text), public.claim_invite(text,text,text)
    from public, anon, authenticated;
grant execute on function public.create_family(text,text,text,text), public.claim_invite(text,text,text) to authenticated;
