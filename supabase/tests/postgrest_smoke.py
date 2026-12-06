"""Exercise the iPhone's RPC payloads through a disposable, loopback PostgREST server.

Set PGHOST, PGPORT, PGUSER, PGDATABASE (theirweek_fixture_*), and POSTGREST_TEST_JWT_SECRET.
Use local PostgreSQL authentication via libpq. Capture files contain only synthetic records.
"""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import hmac
import json
import os
from pathlib import Path
import subprocess
import tempfile
from threading import Barrier
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid


def encoded(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def token(subject, secret, lifetime=600):
    header = encoded(b'{"alg":"HS256","typ":"JWT"}')
    claims = {"sub": subject, "role": "authenticated", "exp": int(time.time()) + lifetime}
    payload = encoded(json.dumps(claims).encode())
    unsigned = header + b"." + payload
    return (unsigned + b"." + encoded(hmac.digest(secret, unsigned, hashlib.sha256))).decode()


def simulator_fixture(path, url, family, child, accounts, secret):
    data = {"postgrestURL": url, "familyID": family, "childID": child}
    for role, user in accounts.items():
        data[role] = {"id": user, "jwt": token(user, secret, lifetime=7200)}
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as output:
        try:
            json.dump(data, output)
            output.close()
            os.replace(output.name, path)
        finally:
            Path(output.name).unlink(missing_ok=True)


def check_queued_audience(rpc, scope, parent, viewer):
    def invite():
        code = rpc("issue_invite", parent, {**scope, "p_role": "viewer"})
        request = rpc("claim_invite", viewer, {"p_code": code, "p_display_name": "Viewer"})
        rpc("decide_invite", parent, {"p_id": request["id"], "p_approve": True}, 204)
        members = rpc("family_members", parent, scope)
        return next(m["member_id"] for m in members if m["user_id"] == viewer)

    membership = invite()
    original = {**scope, "p_id": str(uuid.uuid4()), "p_kind": "story",
                "p_payload": {"status": "published", "caption": "Queued sample"},
                "p_recipients": [viewer], "p_expected_revision": 0, "p_operation_id": str(uuid.uuid4()),
                "p_recipient_memberships": {viewer: membership}}
    unsent = {**original, "p_id": str(uuid.uuid4()), "p_operation_id": str(uuid.uuid4())}
    missing = {**unsent, "p_recipient_memberships": {}}
    assert rpc("create_queued_story", parent, missing, 409)["code"] == "PT409"
    assert rpc("create_queued_story", parent, original)["revision"] == 1
    rpc("revoke_member", parent, {**scope, "p_user_id": viewer}, 204)
    assert rpc("create_queued_story", parent, unsent, 409)["code"] == "PT409"
    rejoined = invite()
    assert membership != rejoined
    assert rpc("create_queued_story", parent, original)["recipients"] == []
    stale = rpc("create_queued_story", parent, unsent, 409)
    assert stale["code"] == "PT409" and stale["message"] == "Story audience changed. Review recipients before publishing."
    assert rpc("sync_family_window", viewer, {**scope, "p_known_version": ""})["records"] == []
    unsent["p_recipient_memberships"] = {viewer: rejoined}
    assert rpc("create_queued_story", parent, unsent)["revision"] == 1
    visible = rpc("sync_family_window", viewer, {**scope, "p_known_version": ""})["records"]
    assert [r["id"] for r in visible] == [unsent["p_id"]]
    rpc("revoke_member", parent, {**scope, "p_user_id": viewer}, 204)
    for story in (unsent, original):
        rpc("delete_record", parent, {**scope, "p_id": story["p_id"], "p_expected_revision": 1,
                                      "p_operation_id": str(uuid.uuid4())}, 204)
    print("Verified queued story membership, committed retry, revocation and rejoin over HTTP.")


def check_direct_join(rpc, scope, parent, coparent, stranger, destination, db):
    invitation = rpc("prepare_parent_invitation_email", parent, {**scope, "p_request_id": str(uuid.uuid4()),
        "p_email": destination, "p_first_name": "Alexis", "p_last_name": "Tester"})
    invite_id = str(uuid.UUID(invitation["id"]))
    # Stand in for a provider acceptance using the delivery function's normal database commands.
    delivery = f"""SELECT public.finish_parent_invitation_delivery('{invite_id}',
        (public.start_parent_invitation_delivery('{invite_id}','{parent}','fixture@example.test')->>'lease')::uuid,
        'fixture-{invite_id}',false);"""
    subprocess.run(["psql", "-Xq", "-v", "ON_ERROR_STOP=1", "-d", db],
                   input=delivery, text=True, check=True, stdout=subprocess.DEVNULL)
    receipt = rpc("parent_invitation_email_status", parent, scope)
    assert receipt["status"] == "sent" and receipt["id"] == invite_id
    code = {"p_code": invitation["code"]}
    window = {**scope, "p_known_version": ""}
    version = rpc("sync_family_window", parent, window)["version"]
    assert rpc("preview_family_invitation", stranger, code) is None
    assert rpc("preview_family_invitation", coparent, code)["family_id"] == scope["p_family_id"]
    assert rpc("get_memberships", coparent) == [] and rpc("list_invites", parent, scope) == []
    rpc("sync_family_window", coparent, window, 403)
    assert rpc("parent_invitation_email_status", parent, scope)["status"] == "sent"
    assert rpc("sync_family_window", parent, window)["version"] == version

    start = Barrier(2)
    def join():
        start.wait(timeout=5)
        return rpc("claim_invite", coparent, {**code, "p_first_name": "Alexis", "p_last_name": "Tester"})

    with ThreadPoolExecutor(max_workers=2) as pool:
        attempts = [pool.submit(join) for _ in range(2)]
        first, retry = (attempt.result() for attempt in attempts)
    assert first == retry and first["status"] == "approved" and first["family_id"] == scope["p_family_id"]
    memberships = rpc("get_memberships", coparent)
    assert len(memberships) == 1 and memberships[0]["member_id"] == first["member_id"]
    assert len(rpc("family_members", parent, scope)) == len(rpc("family_members", coparent, scope)) == 2
    assert rpc("parent_invitation_email_status", parent, scope)["status"] == "joined"
    assert rpc("list_invites", parent, scope) == [] and rpc("list_my_requests", coparent) == []
    assert rpc("sync_family_window", parent, window)["version"] != version
    assert rpc("sync_family_window", coparent, window)["records"] == []
    print("Verified read-only invitation preview, duplicate simultaneous joins, immediate family access, "
          "sender receipt and membership invalidation over two authenticated HTTP sessions.")
    return first


def run(url, capture, fixture, check_rejoined_audience, check_pending_requests=False, direct_invitations=False):
    hosts = {"localhost", "127.0.0.1", "::1"}
    pg_host, pg_db = os.environ["PGHOST"], os.environ["PGDATABASE"]
    parsed = urllib.parse.urlparse(url)
    if pg_host not in hosts or not pg_db.startswith("theirweek_fixture_") or parsed.hostname not in hosts:
        raise ValueError("Use a disposable local database named theirweek_fixture_* and a loopback HTTP server")
    if os.environ.get("PGHOSTADDR") not in hosts | {None} or os.environ.get("PGSERVICE"):
        raise ValueError("Use explicit local libpq connection settings")
    secret = os.environ["POSTGREST_TEST_JWT_SECRET"].encode()
    parent, coparent, stranger = (str(uuid.uuid4()) for _ in range(3))
    viewer = str(uuid.uuid4()) if check_rejoined_audience else None
    # UUIDs are locally generated, before any server data or caller input is used.
    seed = "INSERT INTO auth.users(id) VALUES " + ", ".join("('%s')" % i for i in (parent, coparent, stranger, viewer) if i)
    seed += "; INSERT INTO tw_private.pilot_organizers(user_id) VALUES ('%s');" % parent
    destination = f"alexis+{coparent}@example.test"
    if direct_invitations:
        seed += f" UPDATE auth.users SET email='{destination}',email_confirmed_at=now() WHERE id='{coparent}';"
    subprocess.run(["psql", "-Xq", "-v", "ON_ERROR_STOP=1", "-d", pg_db], input=seed, text=True, check=True)

    def rpc(name, caller, body=None, expected=200, signing_key=secret):
        request = urllib.request.Request(url.rstrip("/") + "/rpc/" + name, method="POST",
            headers={"Content-Type": "application/json", "Authorization": "Bearer " + token(caller, signing_key)},
            data=json.dumps(body or {}).encode())
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                code, raw = response.status, response.read()
        except urllib.error.HTTPError as e:
            code, raw = e.code, e.read()
        allowed = expected if isinstance(expected, tuple) else (expected,)
        assert code in allowed, (name, code, raw.decode(errors="replace"))
        return json.loads(raw) if raw else None

    fid = rpc("create_family", parent, {"p_name": "HTTP fixture", "p_time_zone": "America/Chicago", "p_display_name": "Patrick" if direct_invitations else "Alex"})
    scope = {"p_family_id": fid}
    window = {**scope, "p_known_version": ""}
    if direct_invitations:
        join = check_direct_join(rpc, scope, parent, coparent, stranger, destination, pg_db)
    else:
        code = rpc("issue_invite", parent, {**scope, "p_role": "parent"})
        join = rpc("claim_invite", coparent, {"p_code": code, "p_display_name": "Sam"})
        assert join["status"] == "pending" and join["phrase"]
        rpc("sync_family_window", coparent, window, 403)
        rpc("decide_invite", parent, {"p_id": join["id"], "p_approve": True}, 204)
    people = rpc("family_members", parent, scope)
    assert {p["user_id"] for p in people} == {parent, coparent}
    assert rpc("get_memberships", coparent)[0]["family_id"] == fid
    rpc("sync_family_window", stranger, window, 403)
    rpc("sync_family_window", parent, window, 401, b"intentionally-incorrect-signing-key-for-fixture")
    rid, operation = str(uuid.uuid4()), str(uuid.uuid4())
    command = {**scope, "p_id": rid, "p_kind": "child", "p_payload": {"name": "Example"}, "p_recipients": [],
               "p_expected_revision": 0, "p_operation_id": operation}
    child = rpc("put_record", parent, command)
    assert child["revision"] == 1 and child == rpc("put_record", parent, command)
    proposal = {"type": "exception", "child": rid, "status": "pending", "proposer": parent,
                "baseRevision": "0", "start": "2026-12-12", "end": "2026-12-13", "replacement": coparent}
    change = {**command, "p_id": str(uuid.uuid4()), "p_operation_id": str(uuid.uuid4()),
              "p_kind": "proposal", "p_payload": proposal}
    rpc("put_record", parent, change)
    decision = {**change, "p_expected_revision": 1, "p_operation_id": str(uuid.uuid4()),
                "p_payload": {**proposal, "status": "approved"}}
    rpc("put_record", parent, decision, 403)
    assert rpc("put_record", coparent, decision)["revision"] == 2
    snapshot = rpc("sync_family_window", coparent, window)
    assert {r["id"] for r in snapshot["records"]} == {rid, change["p_id"]}
    assert rpc("sync_family_window", coparent, {**scope, "p_known_version": snapshot["version"]}) == {"version": snapshot["version"]}
    if check_pending_requests:
        from schedule_request_races import check_schedule_requests
        check_schedule_requests(rpc, scope, parent, coparent)
    if viewer:
        check_queued_audience(rpc, scope, parent, viewer)
    if capture:
        capture.mkdir(parents=True, exist_ok=True)
        for name, data in [("snapshot", snapshot), ("members", people), ("request", join)]:
            (capture / (name + ".json")).write_text(json.dumps(data))
    if fixture:
        simulator_fixture(fixture, url.rstrip("/"), fid, rid,
                          {"parent": parent, "coparent": coparent, "outsider": stranger}, secret)
    print("Verified authenticated household, invite, roles, JWT rejection, idempotent write, two-parent approval and snapshot over PostgREST HTTP.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", required=True, help="Loopback PostgREST base, such as http://127.0.0.1:3000")
    parser.add_argument("--capture", type=Path, help="Save synthetic wire responses for a client decoder test")
    parser.add_argument("--simulator-fixture", type=Path, help="Write a mode-0600 simulator fixture with two-hour local test tokens")
    parser.add_argument("--check-rejoined-audience", action="store_true", help="Verify queued stories after a selected guest leaves and rejoins")
    parser.add_argument("--check-pending-requests", action="store_true", help="Run simultaneous parent commands and exact-date reservation checks")
    parser.add_argument("--check-direct-invitations", action="store_true", help="Join through an addressed email invitation with two simultaneous recipient requests")
    args = parser.parse_args()
    run(args.url, args.capture, args.simulator_fixture, args.check_rejoined_audience, args.check_pending_requests, args.check_direct_invitations)
