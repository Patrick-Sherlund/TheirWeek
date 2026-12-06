"""Run the native iPhone test using postgrest_smoke.py's disposable identity file.

python3 supabase/tests/run_iphone_wire.py --fixture /tmp/theirweek-fixture.json --device <simulator-UDID>
"""

import argparse
import http.client
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import tempfile
import threading
from urllib.parse import urlsplit
from uuid import UUID, uuid4


class Gateway(BaseHTTPRequestHandler):
    """Supply the Supabase gateway prefix for standalone PostgREST on loopback."""

    def do_POST(self):
        prefix = "/rest/v1/rpc/"
        if not self.path.startswith(prefix) or not self.path[len(prefix):].isidentifier():
            self.send_error(404)
            return
        size = int(self.headers.get("Content-Length", 0))
        if size <= 0 or size > 1024 * 1024:
            self.send_error(400)
            return
        upstream = http.client.HTTPConnection("127.0.0.1", self.server.postgrest_port, timeout=20)
        try:
            upstream.request("POST", "/rpc/" + self.path[len(prefix):], self.rfile.read(size),
                             {"Content-Type": "application/json", "Authorization": self.headers.get("Authorization", "")})
            response = upstream.getresponse()
            body = response.read()
            self.send_response(response.status)
            self.send_header("Content-Type", response.getheader("Content-Type", "application/json"))
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except OSError:
            self.send_error(502)
        finally:
            upstream.close()

    def log_message(self, *_args):
        pass


def run(args, repo, capture=False):
    return subprocess.run(args, cwd=repo, check=True, stdout=subprocess.PIPE if capture else None, text=True)


def fixture_file(device, repo, bundle, name):
    container = run(["xcrun", "simctl", "get_app_container", device, bundle, "data"], repo, capture=True)
    return Path(container.stdout.strip()) / "Library" / "Caches" / name


def open_review_accounts(fixture):
    """Prepare a disposable one-for-one offer. Only the UI test runner holds the sender token."""
    family, child = fixture["familyID"], fixture["childID"]
    sender, recipient = fixture["parent"], fixture["coparent"]
    gateway = urlsplit(fixture["gatewayURL"])

    def rpc(account, name, body):
        connection = http.client.HTTPConnection(gateway.hostname, gateway.port, timeout=10)
        try:
            connection.request("POST", "/rest/v1/rpc/" + name, json.dumps(body),
                               {"Authorization": "Bearer " + account["jwt"], "Content-Type": "application/json"})
            response = connection.getresponse()
            data = response.read()
            if response.status != 200:
                raise RuntimeError(f"{name} returned {response.status}: {data.decode()}")
            return json.loads(data)
        finally:
            connection.close()

    def command(payload, record=None):
        return {"p_family_id": family, "p_id": record["id"] if record else str(uuid4()), "p_kind": "proposal",
                "p_expected_revision": record["revision"] if record else 0, "p_recipients": [],
                "p_operation_id": str(uuid4()), "p_payload": payload}

    for account, first in [(sender, "Patrick"), (recipient, "Alexis")]:
        profile = {"p_first_name": first, "p_last_name": "Fixture"}
        rpc(account, "resolve_parent_profile", profile)
        rpc(account, "update_parent_profile", profile)
    snapshot = rpc(sender, "sync_family_window", {"p_family_id": family, "p_known_version": ""})
    revision = sum(r["kind"] == "proposal" and r["payload"]["status"] == "approved" for r in snapshot["records"])
    common = {"status": "pending", "proposer": sender["id"], "child": child}
    giving, taking, added = "2026-11-25", "2026-11-27", "2026-11-28"
    for date, owner in [(giving, sender), (taking, recipient), (added, recipient)]:
        baseline = {**common, "type": "exception", "baseRevision": str(revision), "start": date, "end": date,
                    "replacement": owner["id"]}
        pending = rpc(sender, "put_record", command(baseline))
        rpc(recipient, "put_record", command({**pending["payload"], "status": "approved"}, pending))
        revision += 1
    terms = {**common, "type": "swap", "baseRevision": str(revision), "start": taking, "returnNight": giving,
             "replacement": sender["id"], "returnReplacement": recipient["id"], "childIDs": json.dumps([child]),
             "firstNights": json.dumps([taking]), "returnNights": json.dumps([giving])}
    pending = rpc(sender, "put_record", command(terms))
    edited_terms = {**pending["payload"], "firstNights": json.dumps([taking, added])}
    edit = command(edited_terms, pending)
    withdraw = command({**edited_terms, "status": "withdrawn"},
                       {**pending, "revision": pending["revision"] + 1})
    return [
        ("app.theirweek.iphone", "TheirWeekReviewAccount.json", {**recipient, "gatewayURL": fixture["gatewayURL"]}),
        ("app.theirweek.uitests.xctrunner", "TheirWeekTestSender.json",
         {"gatewayURL": fixture["gatewayURL"], "jwt": sender["jwt"], "edit": edit, "withdraw": withdraw}),
    ]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--device", type=UUID, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--open-swap-review", action="store_true",
                        help="Verify a sender withdrawal while a recipient has the Calendar review open.")
    args = parser.parse_args()
    if args.fixture.stat().st_mode & 0o077:
        parser.error("Restrict the disposable fixture to its owner with chmod 600.")
    fixture = json.loads(args.fixture.read_text())
    source = urlsplit(fixture.pop("postgrestURL"))
    if source.scheme != "http" or source.hostname != "127.0.0.1" or not source.port or source.path not in ("", "/"):
        parser.error("The synthetic PostgREST fixture must point to a loopback port.")

    repo = Path(__file__).resolve().parents[2]
    device = str(args.device).upper()
    run(["xcrun", "simctl", "bootstatus", device, "-b"], repo)
    with tempfile.TemporaryDirectory(prefix="TheirWeekWire-") as temporary:
        derived = (args.derived_data or Path(temporary)).resolve()
        result = derived / ("NativeBackend-" + str(uuid4()) + ".xcresult")
        base = ["xcodebuild", "-project", "TheirWeek.xcodeproj", "-scheme", "TheirWeek", "-configuration", "Debug",
                "-destination", "platform=iOS Simulator,id=" + device, "-derivedDataPath", str(derived)]
        run(base + ["build-for-testing", "CODE_SIGNING_ALLOWED=NO",
                    "OTHER_SWIFT_FLAGS=$(inherited) -D THEIRWEEK_POSTGREST_INTEGRATION"], repo)
        app = derived / "Build" / "Products" / "Debug-iphonesimulator" / "TheirWeek.app"
        run(["xcrun", "simctl", "install", device, str(app)], repo)
        if args.open_swap_review:
            run(["xcrun", "simctl", "install", device, str(app.parent / "TheirWeekUITests-Runner.app")], repo)
        with ThreadingHTTPServer(("127.0.0.1", 0), Gateway) as gateway:
            gateway.postgrest_port = source.port
            fixture["gatewayURL"] = "http://127.0.0.1:" + str(gateway.server_port)
            server = threading.Thread(target=gateway.serve_forever, daemon=True)
            server.start()
            try:
                accounts = open_review_accounts(fixture) if args.open_swap_review else [
                    ("app.theirweek.iphone", "TheirWeekPostgRESTFixture.json", fixture)]
                test = ("TheirWeekUITests/CalendarFlowTests/testOpenReviewObservesAuthenticatedSenderWithdrawal"
                        if args.open_swap_review else "TheirWeekTests/NativeBackendIntegrationTests")
                created = []
                try:
                    for bundle, name, account in accounts:
                        identity = fixture_file(device, repo, bundle, name)
                        identity.parent.mkdir(parents=True, exist_ok=True)
                        handle = os.open(identity, os.O_WRONLY | os.O_EXCL | os.O_CREAT, 0o600)
                        created.append((bundle, name, identity))
                        with os.fdopen(handle, "w") as file:
                            json.dump(account, file)
                    run(base + ["test-without-building", "-parallel-testing-enabled", "NO", "-resultBundlePath", str(result),
                                "-only-testing:" + test], repo)
                    summary = run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)],
                                  repo, capture=True)
                    report = json.loads(summary.stdout)
                    if report["result"] != "Passed" or report["passedTests"] != 1 or report["totalTestCount"] != 1:
                        raise RuntimeError("Xcode did not run and pass the selected native integration test.")
                finally:
                    for bundle, name, identity in created:
                        identity.unlink(missing_ok=True)
                        # Installing the test host can migrate its data to a new simulator container.
                        fixture_file(device, repo, bundle, name).unlink(missing_ok=True)
            finally:
                gateway.shutdown()
                server.join()


if __name__ == "__main__":
    main()
