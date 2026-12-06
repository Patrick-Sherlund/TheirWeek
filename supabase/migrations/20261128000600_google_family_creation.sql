-- Keep the pilot allowlist and public creation limit for both supported account providers.
create or replace function public.create_family(p_name text,p_time_zone text,p_display_name text) returns uuid language plpgsql security definer set search_path='' as $$
declare fid uuid; caller uuid:=tw_private.actor();
begin
 perform pg_advisory_xact_lock(hashtextextended(caller::text,0));
 update tw_private.pilot_organizers set consumed=true where user_id=caller and not consumed;
 if not found then
   if not (select public_creation from tw_private.release_settings) or not coalesce((auth.jwt()->'app_metadata'->'providers') ?| array['apple','google'],false) then raise exception 'Family creation requires an unused pilot invitation' using errcode='42501'; end if;
   if exists(select 1 from tw_private.creation_history where user_id=caller and created_at>now()-interval '30 days') then raise exception 'Family creation limit reached'; end if;
 end if;
 if not exists(select 1 from pg_catalog.pg_timezone_names where name=p_time_zone) then raise exception 'Unknown time zone'; end if;
 insert into tw_private.families(name,time_zone) values(trim(p_name),p_time_zone) returning id into fid;
 insert into tw_private.members(family_id,user_id,role,display_name) values(fid,caller,'parent',trim(p_display_name));
 insert into tw_private.creation_history(user_id,family_id) values(caller,fid);return fid;
end $$;
