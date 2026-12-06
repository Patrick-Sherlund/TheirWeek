begin;
insert into auth.users(id) values
  ('00000000-0000-4000-8000-000000000101'),
  ('00000000-0000-4000-8000-000000000102'),
  ('00000000-0000-4000-8000-000000000103');

create function pg_temp.account(n integer, provider text) returns void language plpgsql as $$
declare uid uuid := ('00000000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
begin
  perform set_config('request.jwt.claim.sub',uid::text,true);
  perform set_config('request.jwt.claims', jsonb_build_object(
    'sub',uid,'role','authenticated','app_metadata',jsonb_build_object('providers',jsonb_build_array(provider))
  )::text,true);
end $$;

create function pg_temp.expect_creation_denied(reason text) returns void language plpgsql as $$
begin
  begin
    perform public.create_family('Fixture family','America/Chicago','Alex','Lee');
  exception when insufficient_privilege or raise_exception then
    if sqlerrm = reason then return; end if;
    raise;
  end;
  raise exception 'Expected family creation to be denied';
end $$;

create function pg_temp.expect_setup_status(expected text) returns void language plpgsql as $$
declare actual text := public.organizer_setup_status();
begin
  if actual is distinct from expected then
    raise exception 'Expected organizer setup status %, got %', expected, actual;
  end if;
end $$;

set local role authenticated;
select pg_temp.account(101, 'google');
select pg_temp.expect_setup_status('requires_enrollment');
select pg_temp.expect_creation_denied('Family creation requires an unused pilot invitation');

reset role;
update tw_private.release_settings set public_creation=true where singleton;
set local role authenticated;
select pg_temp.expect_setup_status('eligible');
select public.create_family('Public Google family','America/Chicago','Alex','Lee');
select pg_temp.expect_setup_status('existing_family');
select pg_temp.expect_creation_denied('Family creation limit reached');

select pg_temp.account(102, 'apple');
select pg_temp.expect_setup_status('eligible');
select public.create_family('Public Apple family','America/Chicago','Jamie','Lee');
select pg_temp.expect_creation_denied('Family creation limit reached');

select pg_temp.account(103, 'email');
select pg_temp.expect_setup_status('requires_enrollment');
select pg_temp.expect_creation_denied('Family creation requires an unused pilot invitation');

reset role;
select pg_temp.account(101, 'google');
update tw_private.members set ended_at = now() where user_id = auth.uid();
set local role authenticated;
select pg_temp.expect_setup_status('creation_limited');
select pg_temp.expect_creation_denied('Family creation limit reached');
reset role;
update tw_private.creation_history set created_at = now() - interval '30 days' where user_id = auth.uid();
set local role authenticated;
select pg_temp.expect_setup_status('eligible');
rollback;
