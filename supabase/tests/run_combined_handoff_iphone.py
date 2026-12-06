"""Exercise an authenticated Christmas handoff through the Calendar UI of both parents.

After build-for-testing with -D THEIRWEEK_POSTGREST_INTEGRATION, pass --derived-data,
--device and a mode-0600 --environment JSON for a disposable local PostgREST DB.
The JSON uses PGHOST, PGPORT, PGUSER, PGDATABASE, POSTGREST_TEST_JWT_SECRET and url.
"""
import argparse
import contextlib
import json
import os
import plistlib
import tempfile
from pathlib import Path
import subprocess
import threading
from http.server import ThreadingHTTPServer
from urllib import request
from urllib.parse import urlsplit
from uuid import UUID, uuid4

from postgrest_smoke import token
from run_iphone_wire import Gateway, fixture_file


def create_calendar_family(settings, standalone=False):
    parent, recipient = sorted(str(uuid4()) for _ in range(2))
    source = settings["url"].rstrip("/")
    loopback = {"127.0.0.1", "::1", "localhost"}
    if (urlsplit(source).hostname not in loopback or settings["PGHOST"] not in loopback
            or not settings["PGDATABASE"].startswith("theirweek_fixture_")):
        raise ValueError("The integration fixture requires a disposable local PostgREST database.")
    environment = {**os.environ, **{k: str(v) for k, v in settings.items()
                                   if k in {"PGHOST", "PGUSER", "PGPORT", "PGDATABASE", "PATH", "PGPASSWORD"}}}
    if environment.get("PGSERVICE") or environment.get("PGHOSTADDR") not in loopback | {None}:
        raise ValueError("Use explicit loopback libpq connection settings.")
    seed = (f"insert into auth.users(id) values ('{parent}'), ('{recipient}'); "
            f"insert into tw_private.pilot_organizers(user_id) values ('{parent}');")
    subprocess.run(["psql", "-Xq", "-v", "ON_ERROR_STOP=1"], input=seed, text=True,
                   env=environment, check=True)
    parent_token = token(parent, settings["POSTGREST_TEST_JWT_SECRET"].encode(), lifetime=7200)
    recipient_token = token(recipient, settings["POSTGREST_TEST_JWT_SECRET"].encode(), lifetime=7200)

    def rpc(jwt, function, body):
        call = request.Request(source + "/rpc/" + function, data=json.dumps(body).encode(),
                               headers={"Authorization": "Bearer " + jwt, "Content-Type": "application/json"})
        with request.urlopen(call, timeout=20) as response:
            value = response.read()
            return json.loads(value) if value else None

    family = rpc(parent_token, "create_family", {"p_name": "January family" if standalone else "Christmas family", "p_time_zone": "America/Chicago",
                                                 "p_display_name": "Patrick"})
    scope = {"p_family_id": family}
    invitation = rpc(parent_token, "issue_invite", {**scope, "p_role": "parent"})
    join = rpc(recipient_token, "claim_invite", {"p_code": invitation, "p_display_name": "Alexis"})
    rpc(parent_token, "decide_invite", {"p_id": join["id"], "p_approve": True})

    def save(jwt, kind, payload, existing=None):
        return rpc(jwt, "put_record", {**scope, "p_id": existing["id"] if existing else str(uuid4()), "p_kind": kind,
                   "p_payload": payload, "p_operation_id": str(uuid4()), "p_recipients": [],
                   "p_expected_revision": existing["revision"] if existing else 0})

    cycle = {"pattern": "2–2–3", "anchor": "2026-11-30", "zoneID": "America/Chicago",
             "parentA": parent, "parentB": recipient, "startsWithA": True, "alternateChoiceA": True,
             "blocks": [], "handoffMinute": 540, "startsAtFirstBlock": True}
    children = []
    for index, name in enumerate(["Everett", "Elijah", "Jordon", "Julio"]):
        child = save(parent_token, "child", {"firstName": name, "lastName": "Sherlund", "name": name + " Sherlund"})
        children.append(child["id"])
        pending = save(parent_token, "proposal", {"type": "cycle", "status": "pending", "proposer": parent,
                       "start": cycle["anchor"], "cycle": json.dumps(cycle), "baseRevision": str(index), "child": child["id"]})
        save(recipient_token, "proposal", {**pending["payload"], "status": "approved"}, pending)
    save(parent_token, "event", {"title": "Family gathering", "category": "Family", "date": "2026-11-20",
         "allDay": "true", "location": "House", "repeat": "none", "minute": "540", "endMinute": "600",
         "child": children[0], "childIDs": json.dumps(children)})
    return {"sender": {"id": parent, "jwt": parent_token}, "recipient": {"id": recipient, "jwt": recipient_token}}


@contextlib.contextmanager
def runner_settings(original, account):
    if not account:
        yield original
        return
    settings = plistlib.loads(original.read_bytes())
    settings["TheirWeekUITests"].setdefault("EnvironmentVariables", {})["TW_WIRE_ACCOUNT_ID"] = account
    # Keep __TESTROOT__ relative to the same built Products directory.
    with tempfile.NamedTemporaryFile(dir=original.parent, suffix=".xctestrun") as copy:
        plistlib.dump(settings, copy)
        copy.flush()
        yield copy.name


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--environment", required=True, type=Path)
    parser.add_argument("--device", required=True, type=UUID)
    parser.add_argument("--derived-data", required=True, type=Path)
    parser.add_argument("--results", required=True, type=Path)
    parser.add_argument("--standalone", action="store_true", help="Run the January standalone Change nights flow")
    args = parser.parse_args()
    if args.environment.stat().st_mode & 0o077:
        parser.error("Restrict the local database settings to owner access.")
    settings = json.loads(args.environment.read_text())
    accounts = create_calendar_family(settings, args.standalone)
    repo = Path(__file__).resolve().parents[2]
    products = args.derived_data.resolve() / "Build/Products"
    device = str(args.device).upper()
    run_settings = next(products.glob("TheirWeek_iphonesimulator*.xctestrun"))
    args.results.mkdir(parents=True, exist_ok=True)
    subprocess.run(["xcrun", "simctl", "install", device, str(products / "Debug-iphonesimulator/TheirWeek.app")], check=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), Gateway) as gateway:
        gateway.postgrest_port = urlsplit(settings["url"]).port
        worker = threading.Thread(target=gateway.serve_forever, daemon=True)
        worker.start()
        try:
            if args.standalone:
                suite = "StandaloneOvernightFlowTests"
                tests = [("sender", "testWirePatrickSendsJanuaryOvernight"),
                         ("recipient", "testWireAlexisAcceptsJanuaryOvernight"),
                         ("sender", "testWirePatrickReopensJanuaryResult")]
            else:
                suite = "ScheduledHandoffFlowTests"
                tests = [("sender", "testAuthenticatedChristmasSenderSubmitsOneCombinedRequest"),
                         ("recipient", "testAuthenticatedChristmasRecipientApprovesBothChanges"),
                         ("sender", "testAuthenticatedChristmasSenderReopensApprovedCalendar")]
            for role, test in tests:
                bundle, name = "app.theirweek.iphone", "TheirWeekReviewAccount.json"
                identity = fixture_file(device, repo, bundle, name)
                identity.parent.mkdir(parents=True, exist_ok=True)
                with os.fdopen(os.open(identity, os.O_WRONLY | os.O_EXCL | os.O_CREAT, 0o600), "w") as output:
                    json.dump({**accounts[role], "gatewayURL": f"http://127.0.0.1:{gateway.server_port}"}, output)
                result = args.results / (test + ".xcresult")
                try:
                    with runner_settings(run_settings, accounts[role]["id"] if args.standalone else None) as test_settings:
                        subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", str(test_settings),
                                        "-destination", "id=" + device, "-parallel-testing-enabled", "NO",
                                        f"-only-testing:TheirWeekUITests/{suite}/{test}",
                                        "-resultBundlePath", str(result)], check=True, cwd=repo)
                    summary = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                       "--path", str(result)], text=True)
                    if json.loads(summary)["passedTests"] != 1:
                        raise RuntimeError("The selected connected UI test did not run.")
                finally:
                    identity.unlink(missing_ok=True)
                    with contextlib.suppress(subprocess.CalledProcessError):
                        fixture_file(device, repo, bundle, name).unlink(missing_ok=True)
        finally:
            gateway.shutdown()
            worker.join()


if __name__ == "__main__":
    main()
