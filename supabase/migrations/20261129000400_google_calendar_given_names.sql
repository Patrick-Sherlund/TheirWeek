-- Use the same given names for the dedicated Google calendar as for native exports.
create or replace function public.google_claim(p_lease uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare l tw_private.google_links;
begin
 update tw_private.google_links set state='disconnecting',due_at=now(),remove_events=false where state='authorizing' and token is null and state_until < now()-interval '1 hour';
 update tw_private.google_links set lease=p_lease,lease_until=now()+interval '100 seconds' where id=(select id from tw_private.google_links where state in ('connected','disconnecting')
   and due_at<=now() and (lease_until is null or lease_until<now()) order by due_at for update skip locked limit 1) returning * into l;
 if not found then return null; end if;
 return to_jsonb(l)||jsonb_build_object('maps',(select coalesce(jsonb_agg(to_jsonb(m)-'link_id'),'[]') from tw_private.google_mappings m where link_id=l.id),
   'zone',(select time_zone from tw_private.families where id=l.family_id),
   'members',(
       select coalesce(jsonb_object_agg(m.user_id::text, coalesce(
           tw_private.person_given_name(profile.first_name, null),
           tw_private.person_given_name(m.first_name, m.display_name),
           case when m.role <> 'parent' then initcap(m.role)
                when exists (select 1 from tw_private.organizer_calendar_plans p where p.organizer_member=m.id) then 'Parent'
                else 'Co-parent' end)), '{}')
       from tw_private.members m
       left join tw_private.parent_profiles profile on profile.user_id=m.user_id and m.role='parent'
       where m.family_id=l.family_id and m.ended_at is null and (m.role='parent' or exists (
           select 1 from tw_private.records r where r.family_id=l.family_id and r.kind='proposal'
             and r.payload->>'type'='handoff' and r.payload->>'status'='approved' and r.payload->>'replacement'=m.user_id::text
       ))
   ),
   'records',case when l.state='connected' then (select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'kind',r.kind,'payload',r.payload-'note')),'[]') from tw_private.records r where r.family_id=l.family_id and (r.kind in ('child','event') or (r.kind='proposal' and r.payload->>'status'='approved'))) else '[]'::jsonb end);
end $$;
