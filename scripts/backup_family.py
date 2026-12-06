#!/usr/bin/env python3
"""Create or verify an encrypted TheirWeek pilot backup. Run on an operator's encrypted volume."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import urllib.parse
import urllib.request


RENDITIONS = ("thumb", "preview", "full")
IDENTITY = {name: name for name in RENDITIONS}
UUID_PATTERN = r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
ASSET_PATTERN = re.compile(rf"{UUID_PATTERN}/{UUID_PATTERN}")
MAX_ASSET_BYTES = 6 * 1024 * 1024
MAX_AVATAR_BYTES = 96 * 1024


def physical_renditions(variants):
    if not isinstance(variants, dict) or variants.keys() != IDENTITY.keys():
        raise ValueError("Missing or unexpected logical rendition")
    for target in variants.values():
        if not isinstance(target, str) or target not in IDENTITY or variants[target] != target:
            raise ValueError("Invalid physical rendition mapping")
    return [name for name in RENDITIONS if variants[name] == name]


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def run(*args, **kwargs):
    return subprocess.run(list(map(str, args)), check=True, **kwargs)


def object_source(key, bucket="family-media"):
    base = os.environ["SUPABASE_URL"].rstrip("/")
    parts = urllib.parse.urlparse(base)
    if parts.scheme != "https" and parts.hostname not in ("localhost", "127.0.0.1"):
        raise ValueError("A remote service requires HTTPS")
    token = os.environ["SUPABASE_SERVICE_ROLE_KEY"]
    request = urllib.request.Request(base + "/storage/v1/object/authenticated/" + bucket + "/" + key,
                                     headers={"apikey": token, "Authorization": "Bearer " + token})
    return urllib.request.urlopen(request, timeout=30)


def verify(directory):
    manifest = json.loads((directory / "manifest.json").read_text())
    version = manifest.get("format_version", 1)
    if version not in (1, 2):
        raise ValueError("Unsupported backup manifest version")
    if checksum(directory / "database.dump") != manifest["database_sha256"]:
        raise ValueError("Database archive checksum mismatch")
    run("pg_restore", "--list", directory / "database.dump", stdout=subprocess.DEVNULL)
    sizes = {}
    for key, expected in manifest["objects"].items():
        if not re.fullmatch(rf"{ASSET_PATTERN.pattern}/(thumb|preview|full)\.jpg", key):
            raise ValueError("Invalid object key")
        file = directory / "objects" / key
        if checksum(file) != expected:
            raise ValueError("Object checksum mismatch")
        sizes[key] = file.stat().st_size
        if not 0 < sizes[key] <= MAX_ASSET_BYTES:
            raise ValueError("Unexpected physical rendition size")
    if version == 2:
        physical_keys = set()
        for asset_path, asset in manifest["assets"].items():
            if not ASSET_PATTERN.fullmatch(asset_path):
                raise ValueError("Invalid asset key")
            names = physical_renditions(asset["variants"])
            keys = [f"{asset_path}/{name}.jpg" for name in names]
            physical_keys.update(keys)
            if any(key not in sizes for key in keys):
                raise ValueError("Missing physical rendition")
            total = sum(sizes[key] for key in keys)
            if total != asset["actual_bytes"] or not 0 < total <= MAX_ASSET_BYTES:
                raise ValueError("Distinct object bytes do not match the captured asset")
        if physical_keys != sizes.keys():
            raise ValueError("Physical objects do not match the captured rendition maps")
    else:
        # The original manifest had three distinct objects per asset and no recorded byte totals.
        for asset_path in {key.rsplit("/", 1)[0] for key in sizes}:
            if any(f"{asset_path}/{name}.jpg" not in sizes for name in RENDITIONS):
                raise ValueError("Missing legacy rendition")
    avatars = manifest.get("parent_avatars", {})
    for key, expected in avatars.items():
        if not re.fullmatch(rf"{ASSET_PATTERN.pattern}\.jpg", key):
            raise ValueError("Invalid parent avatar key")
        file = directory / "parent-avatars" / key
        if not 0 < expected["bytes"] <= MAX_AVATAR_BYTES or file.stat().st_size != expected["bytes"] or checksum(file) != expected["sha256"]:
            raise ValueError("Parent avatar does not match the captured profile")
    print("Verified database archive and", len(sizes) + len(avatars), "private media objects.")


def backup(workdir):
    workdir.mkdir(mode=0o700, parents=True, exist_ok=True)
    # A directory lock leaves no manifest entry or stale lock file. The kernel releases it on exit.
    descriptor = os.open(workdir, os.O_RDONLY | os.O_DIRECTORY)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Another backup is using this working directory. Retry after it finishes.")
        backup_locked(workdir)
    finally:
        os.close(descriptor)


def backup_locked(workdir):
    import psycopg
    marker = workdir / ".theirweek-backup"
    if not marker.exists() and any(workdir.iterdir()):
        raise ValueError("Use an empty, dedicated backup working directory")
    project = os.environ["SUPABASE_URL"].rstrip("/")
    if marker.exists() and marker.read_text() != project:
        raise ValueError("This workspace belongs to a different backend")
    marker.write_text(project)
    with psycopg.connect("") as connection:
        connection.execute("set transaction isolation level repeatable read, read only")
        snapshot, captured_at = connection.execute(
            "select pg_export_snapshot(), transaction_timestamp()"
        ).fetchone()
        # Credentials come from libpq environment / .pgpass and never enter process arguments.
        run("pg_dump", "--format=custom", "--no-owner", "--no-acl", "--data-only",
            "--table=tw_private.*", "--table=auth.users", "--table=auth.identities",
            "--table=public.family_invalidations", "--snapshot=" + snapshot,
            "--file", workdir / "database.dump.partial")
        # to_jsonb also reads pre-migration rows whose table has no variants column.
        assets = connection.execute("""
            select a.family_id, a.id, a.actual_bytes, to_jsonb(a)->'variants'
            from tw_private.assets a where a.state in ('ready','attached')
        """).fetchall()
        avatars = []
        if connection.execute("select to_regclass('tw_private.parent_profiles')").fetchone()[0]:
            avatars = connection.execute("""
                select p.user_id, p.avatar_revision, o.bytes, o.digest
                from tw_private.parent_profiles p join tw_private.avatar_operations o on o.revision=p.avatar_revision
                where p.has_avatar and o.state='published'
            """).fetchall()
    os.replace(workdir / "database.dump.partial", workdir / "database.dump")
    old_manifest = workdir / "manifest.json"
    previous = json.loads(old_manifest.read_text()).get("objects", {}) if old_manifest.exists() else {}
    objects = {}
    asset_manifest = {}
    for family, asset, total_bytes, mapping in assets:
        asset_path = f"{family}/{asset}"
        variants = IDENTITY if mapping is None else mapping
        asset_manifest[asset_path] = {"variants": variants, "actual_bytes": total_bytes}
        recovered = 0
        for variant in physical_renditions(variants):
            key = f"{asset_path}/{variant}.jpg"
            file = workdir / "objects" / key
            if not file.is_file() or previous.get(key) != checksum(file):
                file.parent.mkdir(parents=True, exist_ok=True)
                temp = file.with_suffix(".partial")
                with object_source(key) as response, temp.open("wb") as dest:
                    for chunk in iter(lambda: response.read(65536), b""):
                        dest.write(chunk)
                        if dest.tell() > MAX_ASSET_BYTES:
                            raise ValueError("Unexpected variant size")
                os.replace(temp, file)
            recovered += file.stat().st_size
            objects[key] = checksum(file)
        if recovered != total_bytes:
            raise ValueError("Published size does not match the database snapshot. Retry the backup.")
    # Include only objects referenced by this snapshot. Older encrypted snapshots follow retention.
    for file in (workdir / "objects").rglob("*"):
        if file.is_file() and file.relative_to(workdir / "objects").as_posix() not in objects:
            file.unlink()
    avatar_manifest = {}
    for user_id, revision, size, digest in avatars:
        key = f"{user_id}/{revision}.jpg"
        file = workdir / "parent-avatars" / key
        if not file.is_file() or checksum(file) != digest:
            file.parent.mkdir(parents=True, exist_ok=True)
            temp = file.with_suffix(".partial")
            with object_source(key, "parent-avatars") as response, temp.open("wb") as dest:
                dest.write(response.read(MAX_AVATAR_BYTES + 1))
            if temp.stat().st_size != size or size > MAX_AVATAR_BYTES or checksum(temp) != digest:
                raise ValueError("Parent avatar changed during backup. Retry the backup.")
            os.replace(temp, file)
        avatar_manifest[key] = {"bytes": size, "sha256": digest}
    for file in (workdir / "parent-avatars").rglob("*"):
        if file.is_file() and file.relative_to(workdir / "parent-avatars").as_posix() not in avatar_manifest:
            file.unlink()
    manifest = {
        "format_version": 2,
        "parent_avatars": avatar_manifest,
        "captured_at": captured_at.isoformat(),
        "database_sha256": checksum(workdir / "database.dump"),
        "assets": asset_manifest,
        "objects": objects,
    }
    temp_manifest = old_manifest.with_suffix(".partial")
    temp_manifest.write_text(json.dumps(manifest, sort_keys=True))
    os.replace(temp_manifest, old_manifest)
    verify(workdir)
    run("restic", "backup", "--tag", "theirweek-family", ".", cwd=workdir)


def restore_check(snapshot):
    if not re.fullmatch("[a-f0-9]{8,64}", snapshot):
        raise ValueError("Supply the exact restic snapshot ID")
    with tempfile.TemporaryDirectory(prefix="theirweek-restore-") as temp:
        run("restic", "restore", snapshot, "--verify", "--target", temp)
        candidates = [p for p in Path(temp).rglob("manifest.json") if (p.parent / ".theirweek-backup").exists()]
        if len(candidates) != 1:
            raise ValueError("Expected one TheirWeek manifest")
        verify(candidates[0].parent)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("backup").add_argument("workdir", type=Path)
    sub.add_parser("restore-check").add_argument("snapshot")
    args = parser.parse_args()
    if args.command == "backup":
        backup(args.workdir.resolve())
    else:
        restore_check(args.snapshot)
