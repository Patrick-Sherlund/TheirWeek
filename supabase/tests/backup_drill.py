#!/usr/bin/env python3
"""Exercise database and object backup/restore using a disposable local PostgreSQL cluster."""
import hashlib
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
from threading import Thread
from http.server import BaseHTTPRequestHandler, HTTPServer
from uuid import uuid4

import psycopg
from psycopg.types.json import Jsonb

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"
sys.path.insert(0, str(SCRIPTS))
from backup_family import IDENTITY, verify

SCHEMA = """
create schema auth;
create table auth.users(id uuid primary key);
create table auth.identities(id uuid primary key);
create schema tw_private;
create table tw_private.assets(family_id uuid, id uuid primary key, actual_bytes bigint, state text);
create table public.family_invalidations(id uuid);
"""
WITH_ALIASES = """alter table tw_private.assets add column variants jsonb not null
                  default '{"thumb":"thumb","preview":"preview","full":"full"}'"""


WITH_AVATARS = """
create table tw_private.parent_profiles(user_id uuid, avatar_revision uuid, has_avatar boolean);
create table tw_private.avatar_operations(revision uuid primary key, bytes integer, digest text, state text);
"""


def run(env, *arguments, cwd=None):
    result = subprocess.run(arguments, env=env, cwd=cwd, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(result.stdout)
    return result.stdout


def latest(env):
    snapshots = json.loads(run(env, "restic", "snapshots", "--json", "--latest", "1",
                               "--tag", "theirweek-family"))
    return snapshots[0]["id"]


def drill(root, env):
    media = {}
    requests = []
    key_prefix = "/storage/v1/object/authenticated/family-media/"
    avatar_prefix = "/storage/v1/object/authenticated/parent-avatars/"

    class FixtureStorage(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.headers.get("Authorization") != "Bearer fixture-only" or not self.path.startswith((key_prefix, avatar_prefix)):
                self.send_error(403)
                return
            key = self.path[len(avatar_prefix if self.path.startswith(avatar_prefix) else key_prefix):]
            if key not in media:
                self.send_error(404)
                return
            requests.append(key)
            self.send_response(200)
            self.end_headers()
            self.wfile.write(media[key])

        def log_message(self, *args):
            pass

    def insert_photo(connection, family, mapping=None):
        asset = uuid4()
        variants = IDENTITY if mapping is None else mapping
        total = 0
        for name in sorted(set(variants.values())):
            key = f"{family}/{asset}/{name}.jpg"
            media[key] = f"fixture bytes for {key}".encode()
            total += len(media[key])
        if mapping is None:
            connection.execute("insert into tw_private.assets values (%s,%s,%s,'attached')",
                               (family, asset, total))
        else:
            connection.execute("insert into tw_private.assets values (%s,%s,%s,'ready',%s)",
                               (family, asset, total, Jsonb(mapping)))

    def database(name):
        return psycopg.connect(dbname=name, host=env["PGHOST"], user=env["PGUSER"], port=env["PGPORT"])

    family = uuid4()
    for name in ("source", "restored"):
        run(env, "psql", "--dbname=postgres", "--command", f"create database {name}")
        with database(name) as connection:
            connection.execute(SCHEMA)
    with database("source") as connection:
        insert_photo(connection, family)
    with HTTPServer(("127.0.0.1", 0), FixtureStorage) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            env.update(SUPABASE_URL=f"http://127.0.0.1:{server.server_port}", PGDATABASE="source")
            run(env, "restic", "init")
            stage = root / "stage"
            backup = (sys.executable, str(SCRIPTS / "backup_family.py"))
            run(env, *backup, "backup", str(stage))
            assert len(media) == len(requests) == 3

            # Recreate the old metadata layout and check the real encrypted legacy restore path.
            manifest_file = stage / "manifest.json"
            legacy = json.loads(manifest_file.read_text())
            del legacy["format_version"], legacy["assets"]
            manifest_file.write_text(json.dumps(legacy))
            run(env, "restic", "backup", "--tag", "theirweek-family", ".", cwd=stage)
            run(env, *backup, "restore-check", latest(env))

            with database("source") as connection:
                connection.execute(WITH_ALIASES)
                connection.execute(WITH_AVATARS)
                owner, revision = uuid4(), uuid4()
                avatar_key = f"{owner}/{revision}.jpg"
                media[avatar_key] = b"fixture private parent profile"
                digest = hashlib.sha256(media[avatar_key]).hexdigest()
                connection.execute("insert into tw_private.parent_profiles values (%s,%s,true)", (owner, revision))
                connection.execute("insert into tw_private.avatar_operations values (%s,%s,%s,'published')",
                                   (revision, len(media[avatar_key]), digest))
                insert_photo(connection, family, {"thumb":"thumb", "preview":"thumb", "full":"thumb"})
                insert_photo(connection, family, {"thumb":"thumb", "preview":"preview", "full":"preview"})
            run(env, *backup, "backup", str(stage))
            assert len(media) == 7 and sorted(media) == sorted(requests)
            run(env, *backup, "backup", str(stage))
            assert sorted(media) == sorted(requests), "Unchanged physical objects were downloaded again"
        finally:
            server.shutdown()
            thread.join()

    snapshot = latest(env)
    run(env, *backup, "restore-check", snapshot)
    restored = root / "recovery"
    run(env, "restic", "restore", snapshot, "--verify", "--target", str(restored))
    manifest_file, = restored.rglob("manifest.json")
    restored = manifest_file.parent
    manifest = json.loads(manifest_file.read_text())
    with database("restored") as connection:
        connection.execute(WITH_ALIASES)
        connection.execute(WITH_AVATARS)
    run(env, "pg_restore", "--data-only", "--single-transaction", "--exit-on-error",
        "--dbname=restored", str(restored / "database.dump"))
    with database("restored") as connection:
        rows = connection.execute("select family_id,id,variants,actual_bytes from tw_private.assets").fetchall()
        pointer = connection.execute("select user_id,avatar_revision,has_avatar from tw_private.parent_profiles").fetchone()
    assert pointer == (owner, revision, True)
    assert (restored / "parent-avatars" / avatar_key).read_bytes() == media[avatar_key]
    assert manifest["parent_avatars"][avatar_key] == {"bytes": len(media[avatar_key]), "sha256": digest}
    assert len(rows) == 3
    for family_id, asset_id, mapping, byte_count in rows:
        path = f"{family_id}/{asset_id}"
        assert manifest["assets"][path] == {"variants": mapping, "actual_bytes": byte_count}
        for logical in IDENTITY:
            key = f"{path}/{mapping[logical]}.jpg"
            data = (restored / "objects" / key).read_bytes()
            assert data == media[key] and hashlib.sha256(data).hexdigest() == manifest["objects"][key]

    # Tamper only with the disposable restore to prove unique-byte accounting is checked.
    next(iter(manifest["assets"].values()))["actual_bytes"] += 1
    manifest_file.write_text(json.dumps(manifest))
    try:
        verify(restored)
    except ValueError as error:
        assert "bytes do not match" in str(error)
    else:
        raise AssertionError("Verification accepted an invalid physical byte total")
    print("Passed encrypted legacy and alias restores, nine logical renditions, six media objects and one private parent avatar, "
          "incremental reuse, restored SQL maps and rejection of incorrect byte totals.")


def main():
    # Avoid inheriting an operator's connection service, repository or credential commands.
    for name in list(os.environ):
        if name.startswith(("PG", "RESTIC_", "SUPABASE_")):
            del os.environ[name]
    with tempfile.TemporaryDirectory(prefix="tw-backup-drill-") as temp:
        root = Path(temp)
        env = os.environ.copy()
        env.update(PGHOST=str(root), PGPORT="5432", PGUSER="drill", PGDATABASE="postgres",
                   RESTIC_REPOSITORY=str(root / "repository"), RESTIC_PASSWORD=secrets.token_hex(32),
                   RESTIC_CACHE_DIR=str(root / "cache"), SUPABASE_SERVICE_ROLE_KEY="fixture-only")
        # The server listens only on this per-run Unix socket. The media fixture binds to loopback.
        run(env, "initdb", "-D", str(root / "db"), "--username=drill", "--auth-local=trust", "--auth-host=reject")
        with (root / "db" / "postgresql.conf").open("a") as config:
            config.write("\nlisten_addresses = ''\nunix_socket_directories = '" + str(root).replace("'", "''") + "'\n")
        run(env, "pg_ctl", "-D", str(root / "db"), "-l", str(root / "postgres.log"), "-w", "start")
        try:
            drill(root, env)
        finally:
            run(env, "pg_ctl", "-D", str(root / "db"), "-m", "fast", "-w", "stop")


if __name__ == "__main__":
    os.umask(0o077)
    main()
