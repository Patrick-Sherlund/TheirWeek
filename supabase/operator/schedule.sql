-- Apply as the project database operator, after deploying dispatch-jobs. In Vault, configure
-- theirweek_dispatch_url (the HTTPS function URL) and theirweek_dispatch_secret (DISPATCH_SECRET).
begin;
create extension if not exists pg_cron;
create extension if not exists pg_net;
do $$
begin
    if not exists(select 1 from vault.decrypted_secrets where name='theirweek_dispatch_url' and nullif(decrypted_secret,'') is not null)
        or not exists(select 1 from vault.decrypted_secrets where name='theirweek_dispatch_secret' and nullif(decrypted_secret,'') is not null) then
        raise exception 'Configure the two dispatch Vault entries before scheduling';
    end if;
end $$;

create or replace function tw_private.enqueue_dispatch() returns bigint
language plpgsql security definer set search_path='' as $$
declare endpoint text; bearer text;
begin
    select decrypted_secret into strict endpoint from vault.decrypted_secrets where name='theirweek_dispatch_url';
    select decrypted_secret into strict bearer from vault.decrypted_secrets where name='theirweek_dispatch_secret';
    return net.http_post(url:=endpoint,
        headers:=jsonb_build_object('Content-Type','application/json','Authorization','Bearer '||bearer),
        body:='{}'::jsonb,timeout_milliseconds:=90000);
end $$;

create or replace function tw_private.wake_custody_dispatch() returns trigger
language plpgsql security definer set search_path='' as $$
begin
    if not exists(select 1 from inserted_outbox)
        or current_setting('theirweek.dispatch_wakeup_queued',true)='yes' then return null; end if;
    -- pg_net queues in this transaction. Its worker can send only after the family write commits.
    perform tw_private.enqueue_dispatch();
    perform set_config('theirweek.dispatch_wakeup_queued','yes',true);
    return null;
exception when others then
    -- The durable outbox survives a local enqueue error. Do not log Vault values or error details.
    raise log 'TheirWeek custody dispatch wakeup deferred to cron (SQLSTATE %)',SQLSTATE;
    return null;
end $$;

revoke all on function tw_private.enqueue_dispatch(),tw_private.wake_custody_dispatch() from public,anon,authenticated,service_role;
-- The queue temporarily holds the worker bearer. Its headers and destination are operator data.
revoke all on table net.http_request_queue from public,anon,authenticated;
revoke all(url,headers) on table net.http_request_queue from public,anon,authenticated;
create or replace trigger wake_after_custody_outbox_insert
after insert on tw_private.outbox referencing new table as inserted_outbox
for each statement execute function tw_private.wake_custody_dispatch();
alter table tw_private.outbox enable trigger wake_after_custody_outbox_insert;

select cron.schedule('theirweek-dispatch','* * * * *','select tw_private.enqueue_dispatch();');
commit;
