"""Run Change nights lifecycle and reservation tests against a disposable loopback PostgREST database."""

import argparse
import json
import os
import socket
import subprocess
import threading
from concurrent.futures import ThreadPoolExecutor
from http.client import RemoteDisconnected
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib import error, request
from urllib.parse import urlsplit
from uuid import uuid4

from run_combined_handoff_iphone import create_calendar_family
from run_iphone_wire import Gateway


class Family:
    def __init__(self, settings):
        self.settings = settings
        self.accounts = create_calendar_family(settings, standalone=True)
        self.patrick = self.accounts["sender"]["id"]
        self.alexis = self.accounts["recipient"]["id"]
        self.id = self.rpc("sender", "get_memberships", {})[0]["family_id"]
        records = self.window("sender")["records"]
        self.children = {r["payload"]["firstName"]: r["id"] for r in records if r["kind"] == "child"}
        self.cycles = {r["payload"]["child"]: r["id"] for r in records if r["payload"].get("type") == "cycle"}

    def rpc(self, role, name, values):
        call = request.Request(
            self.settings["url"] + "/rpc/" + name,
            data=json.dumps(values).encode(),
            headers={
                "Content-Type": "application/json",
                "Authorization": "Bearer " + self.accounts[role]["jwt"],
            },
        )
        try:
            with request.urlopen(call, timeout=25) as response:
                content = response.read()
                return json.loads(content) if content else None
        except error.HTTPError as exc:
            raise RuntimeError(json.loads(exc.read())["message"]) from exc

    def window(self, role, version=4):
        return self.rpc(
            role, f"sync_family_window_v{version}", {"p_family_id": self.id, "p_known_version": None}
        )

    def save(self, role, payload, record_id=None, revision=0, operation=None):
        return self.rpc(
            role,
            "put_record",
            {
                "p_family_id": self.id,
                "p_id": record_id or str(uuid4()),
                "p_kind": "proposal",
                "p_payload": payload,
                "p_recipients": [],
                "p_operation_id": operation or str(uuid4()),
                "p_expected_revision": revision,
            },
        )

    def plan(self, name):
        # Only this read uses the fixture's SQL operator. All proposals and
        # decisions pass through the production RPC under the two parents' JWTs.
        query = """
            select jsonb_agg(jsonb_build_object('day',d::date,'owner',tw_private.approved_overnight(:'fid',:'child',d::date),
                'transfers',(select coalesce(jsonb_agg(details),'[]') from tw_private.day_handoffs(:'fid',:'child',d::date))))
            from generate_series('2027-01-20'::date,'2027-01-26'::date,'1 day') d;
        """
        env = {
            **os.environ,
            **{k: self.settings[k] for k in ("PATH", "PGHOST", "PGPORT", "PGDATABASE", "PGUSER")},
        }
        rows = subprocess.check_output(
            [
                "psql",
                "-XAtq",
                "-v",
                "ON_ERROR_STOP=1",
                "-v",
                "fid=" + self.id,
                "-v",
                "child=" + self.children[name],
            ],
            text=True,
            input=query,
            env=env,
        )
        return {int(row["day"][-2:]): row for row in json.loads(rows)}

    def proposal(self, dates, names=("Everett", "Julio"), submitter="sender"):
        changes = []
        night_changes = []

        def local(day):
            return "2027-01-" + str(day)

        for name in names:
            child = self.children[name]

            def term(day, src, dst):
                return {
                    "anchor": local(day),
                    "reference": self.cycles[child],
                    "date": local(day),
                    "direction": "pickup",
                    "destination": dst,
                    "source": src,
                    "actor": dst,
                    "zone": "America/Chicago",
                    "location": "",
                    "minute": 540,
                }

            friday = term(22, self.patrick, self.alexis)
            monday = term(25, self.alexis, self.patrick)
            if dates == [23]:
                effects = [
                    {"proposed": term(23, self.alexis, self.patrick)},
                    {"proposed": term(24, self.patrick, self.alexis)},
                ]
            elif dates == [22, 23, 24]:
                effects = [{"current": friday}, {"current": monday}]
            else:
                effects = [{"current": friday, "proposed": {**friday, "date": local(max(dates) + 1)}}]
            changes += [{"childID": child, **effect} for effect in effects]
            night_changes += [
                {"childID": child, "date": local(d), "current": self.alexis, "proposed": self.patrick}
                for d in dates
            ]
        return {
            "type": "overnight",
            "status": "pending",
            "baseRevision": "4",
            "child": self.children[names[0]],
            "childIDs": json.dumps([self.children[n] for n in names]),
            "start": local(min(dates)),
            "proposer": self.accounts[submitter]["id"],
            "replacement": self.patrick,
            "nights": json.dumps([local(d) for d in dates]),
            "overnightChanges": json.dumps(night_changes),
            "handoffChanges": json.dumps(changes),
        }


def fails(substring, fn):
    try:
        fn()
    except RuntimeError as e:
        assert substring.lower() in str(e).lower(), str(e)
        return
    raise AssertionError("Expected rejection: " + substring)


def check_case(settings, dates, expected, names=("Everett", "Julio"), sender="sender"):
    family = Family(settings)
    reviewer = "sender" if sender == "recipient" else "recipient"
    before = {n: family.plan(n) for n in family.children}
    proposal = family.proposal(dates, names, sender)
    record, op = str(uuid4()), str(uuid4())
    pending = family.save(sender, proposal, record, operation=op)
    assert family.save(sender, proposal, record, operation=op) == pending
    for role in ("sender", "recipient"):
        match = [r for r in family.window(role)["records"] if r["id"] == record]
        assert len(match) == 1 and match[0]["payload"] == pending["payload"]
        for version in (2, 3):
            assert record not in [r["id"] for r in family.window(role, version)["records"]]
        assert record not in [r["id"] for r in family.rpc(role, "list_records", {"p_family_id": family.id})]
    assert all(family.plan(n) == before[n] for n in family.children)
    fails("actor", lambda: family.save(sender, {**pending["payload"], "status": "approved"}, record, 1))
    approval, op = {**pending["payload"], "status": "approved"}, str(uuid4())
    result = family.save(reviewer, approval, record, revision=1, operation=op)
    assert result == family.save(reviewer, approval, record, revision=1, operation=op)
    for version in (2, 3):
        fails("Update TheirWeek", lambda: family.window("recipient", version))
    fails("Update TheirWeek", lambda: family.rpc("recipient", "list_records", {"p_family_id": family.id}))
    for name in family.children:
        after = family.plan(name)
        if name not in names:
            assert after == before[name], name
            continue
        for d in range(20, 27):
            assert after[d]["owner"] == (family.patrick if d in dates else before[name][d]["owner"])
        for d in range(22, 26):
            transfers = after[d]["transfers"]
            assert len(transfers) == (1 if d in expected else 0), (d, transfers)
            if transfers:
                assert transfers[0]["currentMinute"] == "540"
                assert transfers[0]["currentActor"] == getattr(family, expected[d])
    print(f"Verified {dates} for {', '.join(names)} with {sender} submitting", flush=True)


def check_conflicts_and_race(settings):
    f = Family(settings)
    original = f.proposal([22])
    bad = json.loads(original["handoffChanges"])
    bad[0]["proposed"]["minute"] = 660
    fails("handoff", lambda: f.save("sender", {**original, "handoffChanges": json.dumps(bad)}))
    fails("overnight", lambda: f.save("sender", {**original, "replacement": f.alexis}))
    record = f.save("sender", original)
    fails("already reserves", lambda: f.save("recipient", f.proposal([22], ("Julio",), "recipient")))
    disjoint = f.save("recipient", f.proposal([22], ("Jordon",), "recipient"))
    f.save("sender", {**disjoint["payload"], "status": "approved"}, disjoint["id"], 1)
    # Approval for an excluded sibling does not change this request’s reviewed terms.
    result = f.save("recipient", {**record["payload"], "status": "approved"}, record["id"], 1)
    assert result["payload"]["baseRevision"] == "5"

    f = Family(settings)
    original = f.proposal([22], ("Everett",))
    record = f.save("sender", original)
    revised = f.proposal([22, 23], ("Everett",), "recipient")
    counter = f.save("recipient", revised, record["id"], 1)
    assert counter["payload"]["recipient"] == f.patrick
    assert f.plan("Everett")[22]["owner"] == f.alexis
    f.save("sender", {**counter["payload"], "status": "declined"}, record["id"], 2)
    assert f.plan("Everett")[22]["owner"] == f.alexis
    pending = f.save("sender", original)
    f.save("sender", {**pending["payload"], "status": "withdrawn"}, pending["id"], 1)
    assert f.plan("Everett")[22]["owner"] == f.alexis
    pending = f.save("sender", original)
    with ThreadPoolExecutor(max_workers=2) as pool:
        contenders = [
            pool.submit(f.save, role, {**pending["payload"], "status": status}, pending["id"], 1)
            for role, status in [("recipient", "approved"), ("sender", "withdrawn")]
        ]
        outcomes = []
        for contender in contenders:
            try:
                outcomes.append(contender.result()["payload"]["status"])
            except RuntimeError as e:
                assert "revision" in str(e).lower()
        assert len(outcomes) == 1
    assert f.plan("Everett")[22]["owner"] == (f.patrick if outcomes[0] == "approved" else f.alexis)

    f = Family(settings)
    pending = f.save("sender", f.proposal([22], ("Everett",)))
    child = f.children["Everett"]
    previous = next(r for r in f.window("sender")["records"] if r["id"] == f.cycles[child])
    cycle = json.loads(previous["payload"]["cycle"])
    cycle["handoffMinute"] = 720
    revised = f.save(
        "sender",
        {
            "type": "cycle",
            "status": "pending",
            "proposer": f.patrick,
            "baseRevision": "4",
            "child": child,
            "start": cycle["anchor"],
            "cycle": json.dumps(cycle),
        },
    )
    f.save("recipient", {**revised["payload"], "status": "approved"}, revised["id"], 1)
    fails(
        "handoff for Everett",
        lambda: f.save("recipient", {**pending["payload"], "status": "approved"}, pending["id"], 1),
    )
    assert f.plan("Everett")[22]["owner"] == f.alexis
    print(
        "Verified tampered terms, per-child reservations, unrelated approval, counterproposal, decline, withdrawal, race and stale handoff",
        flush=True,
    )


def check_transport_variants(settings):
    f = Family(settings)
    child = f.children["Julio"]
    handoff = {
        "type": "handoff",
        "proposer": f.patrick,
        "baseRevision": "4",
        "status": "pending",
        "child": child,
        "childIDs": json.dumps([child]),
        "direction": "pickup",
        "occurrenceDate": "2027-01-22",
        "occurrenceRefs": json.dumps({child: f.cycles[child]}),
        "currentDate": "2027-01-22",
        "currentActor": f.alexis,
        "currentMinute": "540",
        "handoffZone": "America/Chicago",
        "source": f.patrick,
        "destination": f.alexis,
        "start": "2027-01-22",
        "pickupMinute": "615",
        "replacement": f.alexis,
        "location": "Library",
    }
    agreed = f.save("sender", handoff)
    f.save("recipient", {**agreed["payload"], "status": "approved"}, agreed["id"], 1)
    payload = f.proposal([22])
    original = json.loads(payload["handoffChanges"])
    for effect in original:
        if effect["childID"] == child:
            for key in ("current", "proposed"):
                effect[key].update(minute=615, location="Library")
    payload["handoffChanges"] = json.dumps(original)
    pending = f.save("sender", payload)
    f.save("recipient", {**pending["payload"], "status": "approved"}, pending["id"], 1)
    assert f.plan("Julio")[23]["transfers"][0]["currentLocation"] == "Library"
    assert f.plan("Julio")[23]["transfers"][0]["currentMinute"] == "615"
    assert f.plan("Everett")[23]["transfers"][0]["currentMinute"] == "540"
    # Extend the previously moved pickup by another night. Retain its anchor
    # and its child's amended time and location in the second decision.
    payload["start"] = "2027-01-23"
    payload["nights"] = json.dumps([payload["start"]])
    nights = json.loads(payload["overnightChanges"])
    for night in nights:
        night["date"] = payload["start"]
    payload["overnightChanges"] = json.dumps(nights)
    for effect in original:
        effect["current"]["date"] = "2027-01-23"
        effect["proposed"]["date"] = "2027-01-24"
    payload["handoffChanges"] = json.dumps(original)
    pending = f.save("sender", payload)
    f.save("recipient", {**pending["payload"], "status": "approved"}, pending["id"], 1)
    assert f.plan("Julio")[24]["transfers"][0]["currentMinute"] == "615"
    assert not f.plan("Julio")[22]["transfers"] and not f.plan("Julio")[23]["transfers"]
    assert f.plan("Elijah")[22]["transfers"][0]["currentMinute"] == "540"

    f = Family(settings)
    child = f.children["Everett"]
    errand = f.save(
        "sender",
        {
            "type": "pickup",
            "status": "pending",
            "child": child,
            "start": "2027-01-23",
            "pickupMinute": "540",
            "replacement": f.patrick,
            "baseRevision": "4",
            "proposer": f.patrick,
        },
    )
    f.save("recipient", {**errand["payload"], "status": "approved"}, errand["id"], 1)
    fails("different adult", lambda: f.save("sender", f.proposal([22], ("Everett",))))
    assert f.save("sender", f.proposal([22], ("Julio",)))["payload"]["status"] == "pending"

    f = Family(settings)
    child = f.children["Everett"]
    cycle = json.loads(
        next(r for r in f.window("sender")["records"] if r["id"] == f.cycles[child])["payload"]["cycle"]
    )
    cycle.pop("handoffMinute")
    updated = f.save(
        "sender",
        {
            "type": "cycle",
            "status": "pending",
            "baseRevision": "4",
            "proposer": f.patrick,
            "child": child,
            "start": cycle["anchor"],
            "cycle": json.dumps(cycle),
        },
    )
    f.save("recipient", {**updated["payload"], "status": "approved"}, updated["id"], 1)
    terms = f.proposal([22], ("Everett",))
    terms["handoffChanges"] = "[]"
    pending = f.save("sender", terms)
    f.save("recipient", {**pending["payload"], "status": "approved"}, pending["id"], 1)
    assert f.plan("Everett")[22]["owner"] == f.patrick and not f.plan("Everett")[23]["transfers"]
    print(
        "Verified distinct sibling transport amendments, consecutive accepted moves, independent driver conflict and a day-only rotation",
        flush=True,
    )


def check_calendar_dates(settings):
    f = Family(settings)
    child = f.children["Everett"]
    cycle = json.loads(
        next(r for r in f.window("sender")["records"] if r["id"] == f.cycles[child])["payload"]["cycle"]
    )
    cycle.pop("handoffMinute")
    updated = f.save(
        "sender",
        {
            "type": "cycle",
            "status": "pending",
            "baseRevision": "4",
            "proposer": f.patrick,
            "child": child,
            "start": cycle["anchor"],
            "cycle": json.dumps(cycle),
        },
    )
    f.save("recipient", {**updated["payload"], "status": "approved"}, updated["id"], 1)
    dates = ["2026-12-28", "2027-01-01", "2027-01-02", "2027-03-14", "2027-11-07"]
    terms = {
        "type": "overnight",
        "proposer": f.patrick,
        "status": "pending",
        "baseRevision": "5",
        "replacement": f.alexis,
        "nights": json.dumps(dates),
        "start": dates[0],
        "childIDs": json.dumps([child]),
        "child": child,
        "overnightChanges": json.dumps(
            [{"date": d, "childID": child, "current": f.patrick, "proposed": f.alexis} for d in dates]
        ),
        "handoffChanges": "[]",
    }
    pending = f.save("sender", terms)
    f.save("recipient", {**pending["payload"], "status": "approved"}, pending["id"], 1)
    read = next(r for r in f.window("sender")["records"] if r["id"] == pending["id"])
    assert json.loads(read["payload"]["nights"]) == dates
    # Adding a sibling who already has the target invalidates the joint offer.
    sibling = f.children["Elijah"]
    split = f.save(
        "sender",
        {
            "type": "exception",
            "proposer": f.patrick,
            "status": "pending",
            "baseRevision": "6",
            "child": sibling,
            "start": "2027-01-22",
            "end": "2027-01-22",
            "replacement": f.patrick,
        },
    )
    f.save("recipient", {**split["payload"], "status": "approved"}, split["id"], 1)
    blocked = f.proposal([22], ("Everett", "Elijah"))
    blocked["handoffChanges"] = "[]"
    fails("Elijah", lambda: f.save("sender", blocked))
    only_everett = f.proposal([22], ("Everett",))
    only_everett["handoffChanges"] = "[]"
    assert f.save("sender", only_everett)["payload"]["status"] == "pending"
    new_child = str(uuid4())
    f.rpc(
        "sender",
        "put_record",
        {
            "p_family_id": f.id,
            "p_id": new_child,
            "p_kind": "child",
            "p_expected_revision": 0,
            "p_operation_id": str(uuid4()),
            "p_recipients": [],
            "p_payload": {"name": "Taylor", "firstName": "Taylor"},
        },
    )
    fails(
        "Taylor",
        lambda: f.save("sender", {**only_everett, "child": new_child, "childIDs": json.dumps([new_child])}),
    )
    print(
        "Verified a multi-year request over both DST transitions, split siblings, explicit narrowing and unassigned child",
        flush=True,
    )


def check_lost_responses(settings):
    # The iPhone test gateway invokes send_response only after it has read the
    # complete, committed PostgREST response. Drop that client connection once.
    class ReplyDropped(Exception):
        pass

    class UnreliableGateway(Gateway):
        def send_response(self, code, message=None):
            if code == 200 and self.path == "/rest/v1/rpc/put_record" and self.server.lose_next_reply:
                self.server.lose_next_reply = False
                self.connection.shutdown(socket.SHUT_RDWR)
                self.close_connection = True
                raise ReplyDropped()
            super().send_response(code, message)

        def do_POST(self):
            try:
                super().do_POST()
            except ReplyDropped:
                pass

    f = Family(settings)
    record = str(uuid4())
    with ThreadingHTTPServer(("127.0.0.1", 0), UnreliableGateway) as gateway:
        gateway.postgrest_port = urlsplit(settings["url"]).port
        gateway.lose_next_reply = False
        thread = threading.Thread(target=gateway.serve_forever, daemon=True)
        thread.start()
        f.settings = {**settings, "url": f"http://127.0.0.1:{gateway.server_port}/rest/v1"}
        try:

            def lost_then_retried(role, terms, expected_revision):
                operation = str(uuid4())
                gateway.lose_next_reply = True
                try:
                    f.save(role, terms, record, expected_revision, operation)
                except RemoteDisconnected:
                    pass
                else:
                    raise AssertionError("Expected a closed connection before the client's receipt")
                observed = [r for r in f.window("recipient")["records"] if r["id"] == record]
                assert len(observed) == 1 and observed[0]["revision"] == expected_revision + 1
                receipt = f.save(role, terms, record, expected_revision, operation)
                assert receipt == observed[0]
                return receipt

            pending = lost_then_retried("sender", f.proposal([22]), 0)
            assert pending["payload"]["status"] == "pending" and f.plan("Julio")[22]["owner"] == f.alexis
            accepted = lost_then_retried("recipient", {**pending["payload"], "status": "approved"}, 1)
            assert accepted["payload"]["status"] == "approved"
            assert f.plan("Julio")[22]["owner"] == f.patrick and f.plan("Elijah")[22]["owner"] == f.alexis
            for role in ("sender", "recipient"):
                rows = f.window(role)["records"]
                assert (
                    sum(row["kind"] == "proposal" and row["payload"]["status"] == "approved" for row in rows)
                    == 5
                )
                assert [row["revision"] for row in rows if row["id"] == record] == [2]
        finally:
            gateway.shutdown()
            thread.join()
    print(
        "Verified dropped TCP replies after committed send and accept, identical retry receipts, one request and one decision",
        flush=True,
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--environment", type=Path, required=True)
    args = parser.parse_args()
    if args.environment.stat().st_mode & 0o077:
        parser.error("Restrict the fixture settings to owner access.")
    settings = json.loads(args.environment.read_text())
    check_case(settings, [22], {23: "alexis", 25: "patrick"})
    check_case(settings, [22, 23], {24: "alexis", 25: "patrick"}, sender="recipient")
    check_case(settings, [23], {22: "alexis", 23: "patrick", 24: "alexis", 25: "patrick"}, ("Julio",))
    check_case(settings, [22, 23, 24], {}, ("Everett", "Elijah", "Jordon", "Julio"))
    check_conflicts_and_race(settings)
    check_transport_variants(settings)
    check_calendar_dates(settings)
    check_lost_responses(settings)
