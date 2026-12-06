create table public.family_invalidations (
    cursor bigint generated always as identity primary key,
    recipient_id uuid not null references auth.users on delete cascade,
    created_at timestamptz not null default now()
);
alter table public.family_invalidations enable row level security;
revoke all on public.family_invalidations from public,anon,authenticated;
grant select on public.family_invalidations to authenticated;
create policy own_mailbox on public.family_invalidations for select to authenticated using(recipient_id=(select auth.uid()));
create index mailbox_cursor on public.family_invalidations(recipient_id,cursor);
alter publication supabase_realtime add table public.family_invalidations;
create function tw_private.notify_record() returns trigger language plpgsql security definer set search_path = '' as $$
declare r tw_private.records; former tw_private.records;
begin
    if tg_op<>'DELETE' then r:=new; end if;
    if tg_op<>'INSERT' then former:=old; end if;
    insert into public.family_invalidations(recipient_id)
    select m.user_id from tw_private.members m where m.family_id=coalesce(r.family_id,former.family_id) and m.ended_at is null and
      (m.role='parent' or m.id=any(coalesce(r.recipients,'{}')) or m.id=any(coalesce(former.recipients,'{}')) or m.id in (r.author_membership,former.author_membership));
    return null;
end $$;
create trigger refresh_records after insert or update or delete on tw_private.records for each row execute function tw_private.notify_record();
create function tw_private.notify_membership() returns trigger language plpgsql security definer set search_path = '' as $$
begin
    insert into public.family_invalidations(recipient_id) select m.user_id from tw_private.members m where family_id=new.family_id and (m.ended_at is null or m.id=new.id);
    return null;
end $$;
create trigger refresh_members after insert or update on tw_private.members for each row execute function tw_private.notify_membership();

create table tw_private.installations(
    id uuid primary key, user_id uuid not null references auth.users on delete cascade,
    token text not null check(length(token) between 32 and 256 and token ~ '^[0-9a-fA-F]+$'),environment text not null check(environment in ('sandbox','production')),enabled boolean not null
);
create function public.register_installation(p_installation uuid,p_token text,p_environment text,p_enabled boolean) returns void language plpgsql security definer set search_path = '' as $$
begin
    insert into tw_private.installations as i values(p_installation,tw_private.actor(),lower(p_token),p_environment,p_enabled)
    on conflict(id) do update set user_id=excluded.user_id,token=excluded.token,environment=excluded.environment,enabled=excluded.enabled where i.user_id=excluded.user_id or i.token=excluded.token;
    if not found then raise exception 'Installation unavailable'; end if;
end $$;
create function public.unregister_installation(p_installation uuid) returns void language sql security definer set search_path = '' as $$
delete from tw_private.installations where id=p_installation and user_id=tw_private.actor()
$$;
create function public.claim_push_jobs(p_lease uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
declare jobs jsonb;
begin
    delete from public.family_invalidations where created_at<now()-interval '7 days';
    delete from tw_private.outbox where created_at<now()-interval '2 days' or attempts>=10;
    with picked as (select j.id from tw_private.outbox j where available_at<=now() and (expires_at is null or expires_at<=now())
          order by j.id limit 20 for update skip locked),
        claimed as (update tw_private.outbox j set lease=p_lease,expires_at=now()+interval '2 minutes',attempts=j.attempts+1 from picked where j.id=picked.id returning j.*)
        select coalesce(jsonb_agg(jsonb_build_object('id',j.id,'family_id',j.family_id,'record_id',j.record_id,'tokens',coalesce((select jsonb_agg(jsonb_build_object('token',i.token,'environment',i.environment)) from tw_private.installations i
        where i.user_id=j.recipient and i.enabled and exists(select 1 from tw_private.members m where m.family_id=j.family_id and m.user_id=i.user_id and m.role='parent' and m.ended_at is null)),'[]'))),'[]') into jobs from claimed j;
    return jobs;
end $$;
create function public.finish_push_job(p_id bigint,p_lease uuid,p_retry boolean,p_invalid_tokens text[]) returns void language plpgsql security definer set search_path = '' as $$
begin
    delete from tw_private.installations i using tw_private.outbox j where j.id=p_id and j.lease=p_lease and j.recipient=i.user_id and i.token=any(p_invalid_tokens);
    if p_retry then update tw_private.outbox set available_at=now()+make_interval(secs=>least(3600,15*power(2,attempts)::integer)+floor(random()*10)::integer),lease=null,expires_at=null where id=p_id and lease=p_lease;
    else delete from tw_private.outbox where id=p_id and lease=p_lease; end if;
end $$;
create table tw_private.apple_credentials (user_id uuid primary key references auth.users on delete cascade,ciphertext text not null);
create table tw_private.deletion_jobs(user_id uuid primary key,ciphertext text,apple_done boolean not null default false,auth_done boolean not null default false,created_at timestamptz not null default now());
create function public.save_apple_credential(p_user uuid,p_ciphertext text) returns void language sql security definer set search_path = '' as $$
insert into tw_private.apple_credentials values(p_user,p_ciphertext) on conflict(user_id) do update set ciphertext=excluded.ciphertext
$$;
create function public.begin_account_deletion(p_user uuid) returns void language plpgsql security definer set search_path = '' as $$
declare fid uuid; anonym uuid := gen_random_uuid();
begin
    insert into tw_private.deletion_jobs(user_id,ciphertext,apple_done)
    select p_user,c.ciphertext,c.ciphertext is null from (select 1) a left join tw_private.apple_credentials c on c.user_id=p_user on conflict do nothing;
    if not found then return; end if;
    for fid in select distinct family_id from tw_private.members where user_id=p_user order by family_id loop
        perform 1 from tw_private.families where id=fid for update;
        update tw_private.members set ended_at=coalesce(ended_at,now()) where family_id=fid and user_id=p_user;
        update tw_private.invites set status='cancelled' where issuer in (select id from tw_private.members where family_id=fid and user_id=p_user) and status in ('open','pending');
        if exists(select 1 from tw_private.members where family_id=fid and user_id=p_user and role='parent') then
            update tw_private.families set parent_departed=true where id=fid;
            if not exists(select 1 from tw_private.members where family_id=fid and role='parent' and ended_at is null) then
                update tw_private.assets set state='deleting' where family_id=fid;
                delete from tw_private.families where id=fid;
                continue;
            end if;
        end if;
        delete from tw_private.records where family_id=fid and (author=p_user or publisher=p_user)
            and (kind not in ('child','proposal') or (kind='proposal' and payload->>'status'<>'approved'));
        -- Keep shared child profiles and agreed custody while removing the deceased membership identity and optional notes.
        update tw_private.records set author=case when author=p_user then anonym else author end,
            payload=case when kind='proposal' then replace((payload-'note')::text,p_user::text,anonym::text)::jsonb else payload end
        where family_id=fid and kind in ('child','proposal') and (author=p_user or payload::text like '%'||p_user::text||'%');
    end loop;
    update tw_private.assets set state='deleting' where uploader=p_user;
    delete from tw_private.pilot_organizers where user_id=p_user;
    delete from tw_private.installations where user_id=p_user;
end $$;
create function public.pending_deletions() returns jsonb language sql stable security definer set search_path = '' as $$
select coalesce(jsonb_agg(to_jsonb(j)),'[]') from (select user_id,ciphertext,apple_done,auth_done from tw_private.deletion_jobs order by created_at limit 20) j
$$;
create function public.finish_deletion_step(p_user uuid,p_step text) returns void language plpgsql security definer set search_path = '' as $$
begin
    if p_step='apple' then update tw_private.deletion_jobs set apple_done=true,ciphertext=null where user_id=p_user;
    elsif p_step='auth' then update tw_private.deletion_jobs set auth_done=true where user_id=p_user;
    else raise exception 'Unknown deletion step'; end if;
    delete from tw_private.deletion_jobs where user_id=p_user and apple_done and auth_done;
end $$;
revoke all on function public.register_installation(uuid,text,text,boolean),public.unregister_installation(uuid),public.claim_push_jobs(uuid),public.finish_push_job(bigint,uuid,boolean,text[]),public.save_apple_credential(uuid,text),public.begin_account_deletion(uuid),public.pending_deletions(),public.finish_deletion_step(uuid,text) from public,anon,authenticated;
grant execute on function public.register_installation(uuid,text,text,boolean),public.unregister_installation(uuid) to authenticated;
grant execute on function public.claim_push_jobs(uuid),public.finish_push_job(bigint,uuid,boolean,text[]),public.save_apple_credential(uuid,text),public.begin_account_deletion(uuid),public.pending_deletions(),public.finish_deletion_step(uuid,text) to service_role;
revoke all on function tw_private.notify_record(),tw_private.notify_membership(),tw_private.bind_asset() from public,anon,authenticated;
