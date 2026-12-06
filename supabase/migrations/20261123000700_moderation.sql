create table tw_private.blocks(
 family_id uuid not null references tw_private.families on delete cascade, blocker uuid not null references auth.users on delete cascade,
 blocked uuid not null references auth.users on delete cascade, primary key(family_id,blocker,blocked),check(blocker<>blocked)
);
create table tw_private.reports (
 id uuid primary key default gen_random_uuid(), family_id uuid not null references tw_private.families on delete cascade,
 record_id uuid, reporter uuid references auth.users on delete set null, reason text not null check(length(trim(reason)) between 1 and 1000),
 created_at timestamptz not null default now(),resolved_at timestamptz
);
alter table tw_private.blocks enable row level security;
alter table tw_private.reports enable row level security;
create function public.report_content(p_family_id uuid,p_record_id uuid,p_reason text) returns void language plpgsql security definer set search_path = '' as $$
declare m tw_private.members:=tw_private.member(p_family_id);
begin
 if not exists(select 1 from tw_private.records r where r.id=p_record_id and r.family_id=p_family_id and tw_private.visible(r,m)) then raise exception 'Record unavailable'; end if;
 if (select count(*) from tw_private.reports where reporter=m.user_id and created_at>now()-interval '1 hour')>=20 then raise exception 'Report limit reached'; end if;
 insert into tw_private.reports(family_id,record_id,reporter,reason) values(p_family_id,p_record_id,m.user_id,trim(p_reason));
end $$;
create function public.block_member(p_family_id uuid,p_user_id uuid,p_blocked boolean) returns void language plpgsql security definer set search_path = '' as $$
declare m tw_private.members:=tw_private.member(p_family_id);
begin
 if p_blocked then
   if not exists(select 1 from tw_private.members where family_id=p_family_id and user_id=p_user_id and ended_at is null) then raise exception 'Membership unavailable'; end if;
   insert into tw_private.blocks values(p_family_id,m.user_id,p_user_id) on conflict do nothing;
   delete from tw_private.outbox where family_id=p_family_id and recipient=m.user_id;
 else delete from tw_private.blocks where family_id=p_family_id and blocker=m.user_id and blocked=p_user_id; end if;
 insert into public.family_invalidations(recipient_id) values(m.user_id);
end $$;
create function public.list_blocks(p_family_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
 select coalesce(jsonb_agg(blocked),'[]') from tw_private.blocks where family_id=p_family_id and blocker=(tw_private.member(p_family_id)).user_id
$$;
create or replace function tw_private.visible(r tw_private.records,m tw_private.members) returns boolean language sql stable set search_path = '' as $$
select r.family_id=m.family_id and m.ended_at is null
 and (r.kind<>'story' or not exists(select 1 from tw_private.blocks b where b.family_id=m.family_id and b.blocker=m.user_id and b.blocked in (r.author,r.publisher)))
 and (m.role='parent' or (r.kind='story' and ((r.payload->>'status'='published' and m.id=any(r.recipients) and not exists(select 1 from tw_private.exclusions x where x.record_id=r.id and x.member_id=m.id))
 or (m.role='contributor' and r.payload->>'status'='pending' and r.author_membership=m.id))))
$$;
create function tw_private.suppress_blocked_alert() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from tw_private.blocks where family_id=new.family_id and blocker=new.recipient and blocked=auth.uid()) then return null; end if;
 return new;
end $$;
create trigger respect_alert_block before insert on tw_private.outbox for each row execute function tw_private.suppress_blocked_alert();
revoke all on tw_private.blocks,tw_private.reports from public,anon,authenticated;
revoke all on function public.report_content(uuid,uuid,text),public.block_member(uuid,uuid,boolean),public.list_blocks(uuid) from public,anon,authenticated;
grant execute on function public.report_content(uuid,uuid,text),public.block_member(uuid,uuid,boolean),public.list_blocks(uuid) to authenticated;
