"""Run the operator wakeup SQL on a migrated, disposable local PostgreSQL fixture.

Use Psycopg 3, explicit loopback PGHOST and PGDATABASE=theirweek_fixture_operator_*.
The target must have no Vault, Cron, or pg_net schemas. Retire it after the test.
"""
import os
from pathlib import Path
import uuid

import psycopg
from psycopg.types.json import Jsonb


def run():
    hosts = {"127.0.0.1", "::1", "localhost"}
    if (os.environ.get("PGHOST") not in hosts or os.environ.get("PGHOSTADDR") not in hosts | {None}
        or os.environ.get("PGSERVICE") or not os.environ.get("PGDATABASE", "").startswith("theirweek_fixture_operator_")):
        raise ValueError("Use a disposable local theirweek_fixture_operator_* database")

    schedule = (Path(__file__).resolve().parents[1] / "operator" / "schedule.sql").read_text()
    for extension in ("pg_cron", "pg_net"):
        statement = f"create extension if not exists {extension};"
        assert schedule.count(statement) == 1
        schedule = schedule.replace(statement, "")

    with psycopg.connect(autocommit=True) as db, psycopg.connect(autocommit=True) as observer:
        if observer.execute("select exists(select 1 from pg_namespace where nspname in ('net','cron','vault'))").fetchone()[0]:
            raise ValueError("The fixture must have no real or pre-existing delivery schemas")
        observer.execute("""
            create schema vault; create schema cron; create schema net;
            create table vault.decrypted_secrets(name text primary key,decrypted_secret text);
            insert into vault.decrypted_secrets values ('theirweek_dispatch_url','https://fixture.invalid/dispatch'),
                ('theirweek_dispatch_secret','synthetic-test-value');
            create table cron.job(jobname text primary key,schedule text,command text);
            create function cron.schedule(text,text,text) returns bigint language plpgsql as $$
            begin insert into cron.job values($1,$2,$3) on conflict(jobname) do update set command=excluded.command,schedule=excluded.schedule;
                return 1; end $$;
            create table net.http_request_queue(id bigint generated always as identity primary key,url text,headers jsonb,body jsonb,timeout_ms integer);
            grant all on net.http_request_queue to public;
            grant select (headers) on net.http_request_queue to authenticated;
            grant update (url) on net.http_request_queue to anon;
            create function net.http_post(url text,headers jsonb,body jsonb,timeout_milliseconds integer) returns bigint language plpgsql as $$
            declare rid bigint;
            begin
                if current_setting('theirweek.fixture_reject_net',true)='yes' then raise exception 'Synthetic enqueue failure'; end if;
                insert into net.http_request_queue(url,headers,body,timeout_ms) values($1,$2,$3,$4) returning id into rid;
                return rid;
            end $$;
        """)
        observer.execute(schedule)
        observer.execute(schedule)
        assert observer.execute("select count(*) from pg_trigger where tgrelid='tw_private.outbox'::regclass and tgname='wake_after_custody_outbox_insert'").fetchone()[0] == 1
        job = observer.execute("select schedule,command from cron.job where jobname='theirweek-dispatch'").fetchone()
        assert job == ("* * * * *", "select tw_private.enqueue_dispatch();")

        for role in ("anon", "authenticated", "service_role"):
            assert not observer.execute("select has_function_privilege(%s,'tw_private.enqueue_dispatch()','execute') or has_function_privilege(%s,'tw_private.wake_custody_dispatch()','execute')", (role, role)).fetchone()[0]
        for role in ("anon", "authenticated"):
            assert not observer.execute("select has_column_privilege(%s,'net.http_request_queue','headers','select')", (role,)).fetchone()[0]
            assert not observer.execute("select has_column_privilege(%s,'net.http_request_queue','url','update')", (role,)).fetchone()[0]
            assert not observer.execute("select has_table_privilege(%s,'net.http_request_queue','delete')", (role,)).fetchone()[0]

        parent, coparent, child = (uuid.uuid4() for _ in range(3))
        observer.execute("insert into auth.users(id) values(%s),(%s)", (parent,coparent))
        observer.execute("insert into tw_private.pilot_organizers(user_id) values(%s)", (parent,))
        db.execute("set role authenticated")
        def act(user):
            db.execute("select set_config('request.jwt.claim.sub',%s,false),set_config('request.jwt.claims',%s,false)",
                       (str(user), '{"sub":"' + str(user) + '","role":"authenticated"}'))

        act(parent)
        family = db.execute("select public.create_family('Wake fixture','UTC','Parent')").fetchone()[0]
        invite = db.execute("select public.issue_invite(%s,'parent')", (family,)).fetchone()[0]
        act(coparent)
        request = db.execute("select public.claim_invite(%s,'Other parent')", (invite,)).fetchone()[0]
        act(parent)
        db.execute("select public.decide_invite(%s,true)", (request["id"],))
        db.execute("select public.put_record(%s,%s,'child',%s,'{}',0,%s)", (family,child,Jsonb({"name":"Sample"}),uuid.uuid4()))

        payload = Jsonb({"type":"exception","child":str(child),"status":"pending","proposer":str(parent),
                         "baseRevision":"0","start":"2026-12-12","end":"2026-12-13","replacement":str(coparent)})
        def propose(record=None, op=None):
            db.execute("select public.put_record(%s,%s,'proposal',%s,'{}',0,%s)", (family,record or uuid.uuid4(),payload,op or uuid.uuid4()))

        def counts():
            return observer.execute("select (select count(*) from tw_private.outbox where family_id=%s),(select count(*) from net.http_request_queue)",(family,)).fetchone()

        assert counts() == (0,0)
        observer.execute("insert into tw_private.outbox(family_id, recipient, record_id) select %s,%s,%s where false",
                         (family,coparent,child))
        assert counts() == (0,0)
        with db.transaction(force_rollback=True):
            propose()
            assert counts() == (0,0)
        assert counts() == (0,0)
        record, op = uuid.uuid4(),uuid.uuid4()
        with db.transaction():
            propose(record, op)
            propose()
            assert counts() == (0,0)
        assert counts() == (2,1)
        propose(record, op)
        assert counts() == (2,1)
        with db.transaction():
            db.execute("select set_config('theirweek.fixture_reject_net','yes',true)")
            propose()
        assert counts() == (3,1)
        observer.execute(job[1])
        assert counts() == (3,2)
        requests = observer.execute("select url,headers,body,timeout_ms from net.http_request_queue").fetchall()
        expected = ("https://fixture.invalid/dispatch",{"Content-Type":"application/json","Authorization":"Bearer synthetic-test-value"},{},90000)
        assert all(r == expected for r in requests)
        print("Verified operator-only access, repeatable installation, one wake per committed transaction, rolled-back and replayed proposals, enqueue failure isolation and the one-minute cron fallback.")


if __name__ == "__main__":
    run()
