-- One connector per parent, independently encrypted and fenced against the beta EventKit Google transport.
create table tw_private.google_links(
 id uuid primary key default gen_random_uuid(), family_id uuid not null, user_id uuid not null,
 state text not null default 'authorizing' check(state in ('authorizing','connected','reconnect','recovery','disconnecting')),
 state_hash text, state_until timestamptz, google_subject text, token text, calendar_id text,
 create_started boolean not null default false, remove_events boolean not null default false,
 due_at timestamptz not null default now(), updated_at timestamptz, lease uuid, lease_until timestamptz,
 failures integer not null default 0, generation bigint not null default 1,
 unique(family_id,user_id)
);
create unique index google_states on tw_private.google_links(state_hash) where state_hash is not null;
create table tw_private.google_mappings (
 link_id uuid not null references tw_private.google_links on delete cascade, key text not null, event_id text not null,
 day text not null, fingerprint text, checked_at timestamptz,primary key(link_id,key)
);
create function public.google_status(p_family_id uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m tw_private.members:=tw_private.parent(p_family_id); l tw_private.google_links;
begin
 select * into l from tw_private.google_links where family_id=p_family_id and user_id=m.user_id;
 return jsonb_build_object('status',coalesce(l.state,'inactive'),'calendar_id',l.calendar_id,'updated_at',l.updated_at);
end $$;
create function public.google_start(p_family_id uuid,p_state_hash text) returns void language plpgsql security definer set search_path='' as $$
declare m tw_private.members;
begin
 perform 1 from tw_private.families where id=p_family_id for update;
 m:=tw_private.parent(p_family_id);
 if length(p_state_hash)<>64 then raise exception 'Invalid consent state'; end if;
 if exists(select 1 from tw_private.writers where family_id=p_family_id and user_id=m.user_id and transport='google-eventkit' and expires_at>now()) then raise exception 'Disconnect the Google calendar on your iPhone first'; end if;
 insert into tw_private.google_links as l(family_id,user_id,state_hash,state_until) values(p_family_id,m.user_id,p_state_hash,now()+interval '10 minutes') on conflict(family_id,user_id) do update set state_hash=excluded.state_hash,state_until=excluded.state_until,state='authorizing',generation=l.generation+1 where l.state in ('authorizing','reconnect');
 if not found then raise exception 'Google already connected or awaiting recovery'; end if;
end $$;
create function public.google_consume_state(p_hash text) returns jsonb language plpgsql security definer set search_path='' as $$
declare l tw_private.google_links;
begin
 update tw_private.google_links c set state_hash=null,state_until=null where state_hash=p_hash and state_until>now() and state='authorizing'
 and exists(select 1 from tw_private.members where family_id=c.family_id and user_id=c.user_id and role='parent' and ended_at is null) returning * into l;
 if not found then raise exception 'Consent expired or already used'; end if;
 return jsonb_build_object('id',l.id,'user_id',l.user_id,'google_subject',l.google_subject,'generation',l.generation);
end $$;
create function public.google_authorized(p_id uuid,p_generation bigint,p_token text,p_subject text) returns void language plpgsql security definer set search_path='' as $$
begin
 update tw_private.google_links l set token=p_token,google_subject=p_subject,state='connected',due_at=now(),failures=0 where id=p_id and generation=p_generation and state='authorizing' and state_hash is null and (google_subject is null or google_subject=p_subject)
 and exists(select 1 from tw_private.members where family_id=l.family_id and user_id=l.user_id and role='parent' and ended_at is null);
 if not found then raise exception 'Consent unavailable or Google account changed'; end if;
end $$;
create function public.google_change(p_family_id uuid,p_action text,p_remove boolean) returns void language plpgsql security definer set search_path='' as $$
declare m tw_private.members:=tw_private.parent(p_family_id);
begin
 if p_action='sync' then update tw_private.google_links set due_at=now(),generation=generation+1 where family_id=p_family_id and user_id=m.user_id and state='connected';
 elsif p_action='disconnect' then update tw_private.google_links set due_at=now(),state='disconnecting',remove_events=p_remove,generation=generation+1,state_hash=null where family_id=p_family_id and user_id=m.user_id;
 else raise exception 'Invalid action'; end if;
 if not found then raise exception 'No active connector'; end if;
end $$;
create or replace function public.claim_calendar_writer(p_family_id uuid,p_installation uuid,p_transport text) returns boolean language plpgsql security definer set search_path='' as $$
declare m tw_private.members;
begin
 perform 1 from tw_private.families where id=p_family_id for update; m:=tw_private.parent(p_family_id);
 if p_transport='google-eventkit' and exists(select 1 from tw_private.google_links where family_id=p_family_id and user_id=m.user_id) then return false; end if;
 insert into tw_private.writers as w values(p_family_id,m.user_id,p_transport,p_installation,now()+interval '90 seconds') on conflict(family_id,user_id,transport) do update set installation=excluded.installation,expires_at=excluded.expires_at where w.installation=excluded.installation or w.expires_at<=now();
 return found;
end $$;
create function tw_private.changed_google_calendar() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_op in ('UPDATE','DELETE') then
   if old.kind not in ('child','event','proposal') then return null; end if;
 elsif new.kind not in ('child','event','proposal') then return null; end if;
 update tw_private.google_links set due_at=now(),generation=generation+1 where family_id=coalesce(new.family_id,old.family_id) and state='connected';
 return null;
end $$;
create trigger update_google_dirty after insert or update or delete on tw_private.records for each row execute function tw_private.changed_google_calendar();
create function tw_private.close_google_membership() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_op='DELETE' or new.ended_at is not null then update tw_private.google_links set state='disconnecting',remove_events=false,state_hash=null,due_at=now(),generation=generation+1 where family_id=old.family_id and user_id=old.user_id; end if;
 return null;
end $$;
create trigger disconnect_departed_google after update or delete on tw_private.members for each row execute function tw_private.close_google_membership();
create function public.google_claim(p_lease uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare l tw_private.google_links;
begin
 update tw_private.google_links set state='disconnecting',due_at=now(),remove_events=false where state='authorizing' and token is null and state_until < now()-interval '1 hour';
 update tw_private.google_links set lease=p_lease,lease_until=now()+interval '100 seconds' where id=(select id from tw_private.google_links where state in ('connected','disconnecting')
   and due_at<=now() and (lease_until is null or lease_until<now()) order by due_at for update skip locked limit 1) returning * into l;
 if not found then return null; end if;
 return to_jsonb(l)||jsonb_build_object('maps',(select coalesce(jsonb_agg(to_jsonb(m)-'link_id'),'[]') from tw_private.google_mappings m where link_id=l.id),
   'zone',(select time_zone from tw_private.families where id=l.family_id),
   'members',(select coalesce(jsonb_object_agg(user_id::text,display_name),'{}') from tw_private.members where family_id=l.family_id and role='parent' and ended_at is null),
   'records',case when l.state='connected' then (select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'kind',r.kind,'payload',r.payload-'note')),'[]') from tw_private.records r where r.family_id=l.family_id and (r.kind in ('child','event') or (r.kind='proposal' and r.payload->>'status'='approved'))) else '[]'::jsonb end);
end $$;
-- A lease/generation check immediately before each remote mutation cancels outdated jobs.
create function public.google_progress(p_id uuid,p_lease uuid,p_generation bigint,p_action text,p_data jsonb) returns boolean language plpgsql security definer set search_path='' as $$
declare l tw_private.google_links;
begin
 select * into l from tw_private.google_links where id=p_id and lease=p_lease and lease_until>now() for update;
 if not found then return false; end if;
 if l.generation<>p_generation then update tw_private.google_links set lease=null,lease_until=null,due_at=now() where id=l.id; return false; end if;
 if p_action='fence' then return true;
 elsif p_action='create' then
   if l.create_started or l.calendar_id is not null then return false; end if;
   update tw_private.google_links set create_started=true where id=l.id;
 elsif p_action='calendar' then update tw_private.google_links set calendar_id=p_data->>'calendar_id' where id=l.id;
 elsif p_action='mapping' then
   insert into tw_private.google_mappings(link_id,key,event_id,day,fingerprint,checked_at) values(l.id,p_data->>'key',p_data->>'event_id',p_data->>'day',p_data->>'fingerprint',now())
    on conflict(link_id,key) do update set day=excluded.day,fingerprint=excluded.fingerprint,checked_at=excluded.checked_at;
 elsif p_action='forget' then delete from tw_private.google_mappings where link_id=l.id and key=p_data->>'key';
 elsif p_action='disconnected' then delete from tw_private.google_links where id=l.id;
 elsif p_action in ('recovery','reconnect') then update tw_private.google_links set state=p_action,lease=null,lease_until=null where id=l.id;
 elsif p_action='retry' then update tw_private.google_links set failures=failures+1,lease=null,lease_until=null,due_at=now()+make_interval(secs=>least(3600,15*power(2,least(failures,8))::integer)+floor(random()*9)::integer) where id=l.id;
 elsif p_action='more' then update tw_private.google_links set failures=0,lease=null,lease_until=null,due_at=now() where id=l.id;
 elsif p_action='done' then update tw_private.google_links set failures=0,lease=null,lease_until=null,updated_at=now(),due_at=now()+interval '6 hours' where id=l.id;
 else raise exception 'Unknown progress'; end if;
 return true;
end $$;
alter table tw_private.google_links enable row level security;
alter table tw_private.google_mappings enable row level security;
revoke all on tw_private.google_links,tw_private.google_mappings from public,anon,authenticated;
revoke all on function public.google_status(uuid),public.google_start(uuid,text),public.google_consume_state(text),public.google_authorized(uuid,bigint,text,text),public.google_change(uuid,text,boolean),public.google_claim(uuid),public.google_progress(uuid,uuid,bigint,text,jsonb) from public,anon,authenticated;
grant execute on function public.google_status(uuid),public.google_start(uuid,text),public.google_change(uuid,text,boolean) to authenticated;
grant execute on function public.google_consume_state(text),public.google_authorized(uuid,bigint,text,text),public.google_claim(uuid),public.google_progress(uuid,uuid,bigint,text,jsonb) to service_role;
