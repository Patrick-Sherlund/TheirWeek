"""Exercise schedule commands through two authenticated PostgREST connections to the test household."""
import json
import subprocess
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor


def identifier():
    return str(uuid.uuid4())


def sql(statement):
    return subprocess.check_output(["psql", "-XqAt", "-v", "ON_ERROR_STOP=1", "-c", statement], text=True).strip()


def race(family, first, second):
    """Hold the household lock until both incoming RPC transactions are waiting for it."""
    with subprocess.Popen(["psql", "-XqAt", "-v", "ON_ERROR_STOP=1"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as locker:
        locker.stdin.write(f"begin; select pg_backend_pid() from tw_private.families where id='{family}' for update;\n")
        locker.stdin.flush()
        pid = int(locker.stdout.readline())
        gate = threading.Barrier(2)

        def send(operation):
            gate.wait(timeout=4)
            return operation()

        with ThreadPoolExecutor(max_workers=2) as pool:
            futures = [pool.submit(send, fn) for fn in [first, second]]
            try:
                limit = time.monotonic() + 5
                while time.monotonic() < limit:
                    blocked = sql(f"""with recursive waiters(pid) as (
                      values({pid}) union
                      select a.pid from pg_stat_activity a join waiters w on w.pid=any(pg_blocking_pids(a.pid))
                    ) select count(*)-1 from waiters""")
                    if int(blocked) >= 2:
                        break
                    time.sleep(0.02)
                else:
                    raise AssertionError("Two simultaneous commands did not reach the family lock")
            finally:
                locker.stdin.write("commit;\n\\q\n")
                locker.stdin.flush()
            return [future.result(timeout=10) for future in futures]


def check_schedule_requests(rpc, scope, patrick, alexis):
    family = str(uuid.UUID(scope["p_family_id"]))
    day = lambda n: "2026-11-" + str(n)
    december = lambda n: f"2026-12-{n:02}"
    revision = lambda: sql(f"select schedule_revision from tw_private.families where id='{family}'")

    def command(payload, record=None, version=0, kind="proposal"):
        return {**scope, "p_id": record or identifier(), "p_kind": kind, "p_payload": payload, "p_recipients": [],
                "p_operation_id": identifier(), "p_expected_revision": version}

    def put(caller, cmd, expected=200):
        return rpc("put_record", caller, cmd, expected)

    def decide(caller, record, status, expected=200):
        return put(caller, command({**record["payload"], "status": status}, record["id"], record["revision"]), expected)

    def snapshot(caller, compatible=False):
        return {r["id"]: r for r in rpc("sync_family_window" if compatible else "sync_family_window_v2", caller, {**scope, "p_known_version": ""})["records"]}

    def pending(caller, child, start, change_type):
        return {"status": "pending", "proposer": caller, "type": change_type, "baseRevision": revision(),
                "start": start, "child": child}

    def overnight(caller, child, start, end):
        return command({**pending(caller, child, start, "exception"), "end": end, "replacement": caller})

    def pickup(caller, child, start, children=None):
        p = {**pending(caller, child, start, "pickup"), "replacement": caller, "pickupMinute": "540", "location": "School"}
        if children:
            p["childIDs"] = json.dumps(children)
        return command(p)

    names = ["Everett", "Elijah", "Jordon", "Julio", "Other sibling"]
    children = [put(patrick, command({"name": name, "firstName": name}, kind="child"))["id"] for name in names]
    for child in children:
        cycle = {"pattern": "2–2–3", "anchor": day(25), "zoneID": "America/Chicago", "parentA": patrick,
                 "parentB": alexis, "startsWithA": True, "alternateChoiceA": True, "startsAtFirstBlock": True, "blocks": []}
        proposal = put(patrick, command({**pending(patrick, child, day(25), "cycle"), "cycle": json.dumps(cycle)}))
        decide(alexis, proposal, "approved")

    def swap(taking, giving):
        return command({**pending(patrick, children[0], taking[0], "swap"),
                        "childIDs": json.dumps(children[:4]), "firstNights": json.dumps(taking),
                        "returnNights": json.dumps(giving), "returnNight": giving[0],
                        "replacement": patrick, "returnReplacement": alexis})

    def owners(child, dates):
        keys = ",".join(f"('{key}'::date)" for key in dates)
        return sql(f"""select tw_private.approved_overnight('{family}', '{child}', d)
              from (values {keys}) t(d) order by d""").splitlines()

    def check_conflict(result, key, record_id):
        assert result["code"] == "PT409" and key in result["message"] and result["details"] == record_id, result

    pictured = [day(25), day(26), day(27), day(28)]
    request = swap(pictured[2:], pictured[:2])
    proposal, replay = race(family, lambda: put(patrick, request), lambda: put(patrick, request))
    assert proposal == replay and proposal["revision"] == 1
    assert sql(f"select count(*) from tw_private.outbox where record_id='{proposal['id']}'") == "1"
    receipt = proposal["payload"]
    assert receipt["recipient"] == alexis and receipt["proposer"] == patrick and receipt["submittedAt"].endswith("Z")
    assert snapshot(patrick)[proposal["id"]] == snapshot(alexis)[proposal["id"]] == proposal
    before = [patrick, patrick, alexis, alexis]
    assert owners(children[0], pictured) == before
    for caller in [patrick, alexis]:
        for key in pictured:
            check_conflict(put(caller, pickup(caller, children[4], key), 409), key, proposal["id"])
    pickup12 = put(alexis, pickup(alexis, children[4], december(12)))
    assert snapshot(alexis)[pickup12["id"]]["payload"]["recipient"] == patrick
    available = put(patrick, overnight(patrick, children[4], day(29), day(29)))
    decide(patrick, available, "withdrawn")
    # Calendar events do not inspect or reserve schedule dates.
    ordinary = command({"title": "Appointment", "date": day(25), "child": children[0]}, kind="event")
    put(patrick, ordinary)
    closure = command({"title": "School break", "date": day(26), "endDate": day(28),
                       "allDay": "true", "calendar": "School", "child": children[0]}, kind="event")
    put(alexis, closure)

    withdrawn = decide(patrick, proposal, "withdrawn")
    assert withdrawn["payload"]["submittedAt"] == receipt["submittedAt"] and owners(children[0], pictured) == before
    second = put(patrick, swap(pictured[2:], pictured[:2]))
    declined = decide(alexis, second, "declined")
    assert declined["payload"]["status"] == "declined" and owners(children[0], pictured) == before
    third = put(patrick, swap(pictured[2:], pictured[:2]))
    results = race(family, lambda: decide(alexis, third, "approved", (200, 409, 500)),
                   lambda: decide(patrick, third, "withdrawn", (200, 409, 500)))
    assert sum(r.get("revision") == 2 for r in results) == 1 and any(r.get("code") == "40001" for r in results), results
    winner = snapshot(patrick)[third["id"]]
    assert snapshot(alexis)[third["id"]] == winner
    accepted = winner["payload"]["status"] == "approved"
    if not accepted:
        assert owners(children[0], pictured) == before
        fourth = put(patrick, swap(pictured[2:], pictured[:2]))
        decide(alexis, fourth, "approved")
    for child in children[:4]:
        assert owners(child, pictured) == [alexis, alexis, patrick, patrick]
    assert owners(children[4], pictured) == before

    # A stale proposal can be declined while its original reservation remains intact.
    stale = decide(patrick, pickup12, "approved", (400, 409))
    assert "Calendar has changed" in stale["message"]
    check_conflict(put(patrick, overnight(patrick, children[4], december(12), december(12)), 409),
                   december(12), pickup12["id"])
    decide(patrick, pickup12, "declined")
    prior_pickup_owner = owners(children[0], [december(12)])
    p = put(alexis, pickup(alexis, children[0], december(12), [children[0],children[1]]))
    assert decide(patrick, p, "approved")["payload"]["pickupMinute"] == "540"
    assert owners(children[0], [december(12)]) == prior_pickup_owner

    gapped = put(patrick, swap([december(2),december(3)], [day(30),december(4)]))
    middle = put(alexis, overnight(alexis, children[4], december(1), december(1)))
    check_conflict(put(alexis, pickup(alexis, children[4], december(3)), 409), december(3), gapped["id"])
    decide(alexis, middle, "withdrawn")
    decide(patrick, gapped, "withdrawn")

    # Editing replaces the pending terms under the same receipt. Clients cannot
    # overwrite the recipient/sent date or approve a version they did not see.
    original = put(patrick, swap([december(2), december(3)], [day(30), december(4)]))
    original_terms = original["payload"]
    edit_terms = {**swap([december(2)], [day(30)])["p_payload"],
                  "childIDs": json.dumps(children[:2]), "submittedAt": "2000-01-01T00:00:00Z", "recipient": patrick}
    edit = command(edit_terms, original["id"], original["revision"])
    assert put(alexis, edit, (401, 403))["code"] == "42501"
    edited = put(patrick, edit)
    assert put(patrick, edit) == edited
    assert edited["id"] == original["id"] and edited["revision"] == original["revision"] + 1
    assert edited["payload"]["submittedAt"] == original_terms["submittedAt"] and edited["payload"]["recipient"] == alexis
    assert snapshot(patrick)[edited["id"]] == snapshot(alexis)[edited["id"]] == edited
    for child in children[:4]:
        assert owners(child, [day(30), december(2)]) == [patrick, alexis]
    assert decide(alexis, original, "approved", (409, 500))["code"] == "40001"
    released = put(alexis, pickup(alexis, children[0], december(3)))
    decide(alexis, released, "withdrawn")
    decide(patrick, edited, "withdrawn")

    original = put(patrick, swap([december(2), december(3)], [day(30), december(4)]))
    edit = command(edit_terms, original["id"], original["revision"])
    results = race(family, lambda: put(patrick, edit, (200, 409, 500)),
                   lambda: decide(alexis, original, "approved", (200, 409, 500)))
    assert sum(row.get("revision") == 2 for row in results) == 1
    assert any(row.get("code") == "40001" for row in results)
    winner = snapshot(alexis)[original["id"]]
    if winner["payload"]["status"] == "pending":
        accepted = decide(alexis, winner, "approved")
        assert owners(children[0], [day(30), december(2), december(3), december(4)]) == [alexis, patrick, alexis, patrick]
        assert owners(children[2], [day(30), december(2)]) == [patrick, alexis]
    else:
        accepted = winner
        assert owners(children[0], [day(30), december(2), december(3), december(4)]) == [alexis, patrick, patrick, alexis]
    reopening = command(edit_terms, accepted["id"], accepted["revision"])
    assert "final" in put(patrick, reopening, 400)["message"]
    assert snapshot(patrick)[accepted["id"]] == accepted
    print("Pending swap edits retained ID, reviewer and sent date, released removed nights, and rejected stale reviews and final-state edits.")

    # Different parents, different children, overlapping types. Both writes are
    # verifiably blocked on the same lock before either can reserve the date.
    requests = [pickup(patrick, children[0], december(20)), overnight(alexis, children[4], december(19), december(21))]
    results = race(family, lambda: put(patrick, requests[0], (200,409)), lambda: put(alexis, requests[1], (200,409)))
    good = next(r for r in results if "id" in r)
    error = next(r for r in results if "code" in r)
    check_conflict(error, december(20), good["id"])
    assert sum(r["p_id"] in snapshot(patrick) for r in requests) == 1
    sender = good["payload"]["proposer"]
    recipient = good["payload"]["recipient"]
    # A counteroffer replaces the prior dated reservation and reverses the parties.
    counter = pickup(recipient, children[4], december(22))["p_payload"]
    edited = put(recipient, command(counter, good["id"], good["revision"]))
    assert edited["payload"]["recipient"] == sender and edited["payload"]["submittedAt"] > good["payload"]["submittedAt"]
    reuse = put(sender, pickup(sender, children[0], december(20)))
    decide(sender, reuse, "withdrawn")
    check_conflict(put(sender, pickup(sender, children[0], december(22)), 409), december(22), edited["id"])
    decide(recipient, edited, "withdrawn")
    print("Two authenticated PostgreSQL/PostgREST parent sessions passed the pictured swap, exact/gapped date reservations,"
          " pickup, duplicate send, overlapping submits, competing decisions, stale acceptance, counter, release and refresh checks.")

    # Exercise the occurrence-based path over the same iPhone RPC contract.
    # Schedules from this setup have distinct per-child IDs and one shared batch.
    siblings = [put(patrick, command({"name": name}, kind="child"))["id"]
                for name in ["Everett", "Elijah", "Jordon", "Julio"]]
    refs = {child: identifier() for child in siblings}
    cycle = {"pattern": "Alternating weeks", "anchor": day(20), "zoneID": "America/Chicago",
             "parentA": alexis, "parentB": patrick, "startsWithA": True, "alternateChoiceA": True,
             "blocks": [], "handoffMinute": 540, "handoffLocation": "Alexis’s home"}
    initial = [{"id": refs[child], "payload": {**pending(patrick, child, day(20), "cycle"), "cycle": json.dumps(cycle)}}
               for child in siblings]
    rpc("submit_custody_setup", patrick, {**scope, "p_operation_id": identifier(), "p_child_ids": siblings,
                                         "p_proposals": initial, "p_entire_family": False})
    for ref in refs.values():
        decide(alexis, snapshot(alexis)[ref], "approved")
    assert len({snapshot(patrick)[ref]["custody_setup_id"] for ref in refs.values()}) == 1

    def handoff(children):
        return {**pending(patrick, children[0], day(27), "handoff"), "occurrenceDate": day(27), "currentDate": day(27),
                "occurrenceRefs": json.dumps({child: refs[child] for child in children}), "childIDs": json.dumps(children),
                "currentActor": patrick, "currentMinute": "540", "currentLocation": "Alexis’s home",
                "source": alexis, "destination": patrick, "direction": "pickup", "handoffZone": "America/Chicago",
                "replacement": patrick, "pickupMinute": "600", "location": "School entrance"}

    def effective(child):
        return json.loads(sql(f"select tw_private.agreed_handoff('{family}','{child}','2026-11-27','{refs[child]}')"))

    submitting = command(handoff(siblings[:2]))
    original, duplicate = race(family, lambda: put(patrick, submitting), lambda: put(patrick, submitting))
    assert original == duplicate == snapshot(alexis)[original["id"]]
    assert original["id"] not in snapshot(alexis, compatible=True)
    assert original["payload"]["recipient"] == alexis and all(effective(child)["currentMinute"] == "540" for child in siblings)
    stale = put(patrick, command(handoff(siblings[2:])))
    approved = decide(alexis, original, "approved")
    assert approved == snapshot(patrick)[original["id"]] == snapshot(alexis)[original["id"]] and approved["resolved_at"]
    assert [effective(child)["currentMinute"] for child in siblings] == ["600", "600", "540", "540"]
    assert [effective(child)["currentLocation"] for child in siblings] == ["School entrance"]*2 + ["Alexis’s home"]*2
    assert all(owners(child, [day(26), day(27)]) == [alexis, patrick] for child in siblings)
    legacy_receipt = snapshot(patrick, compatible=True)[approved["id"]]["payload"]
    assert legacy_receipt["type"] == "pickup" and "pickupMinute" not in legacy_receipt
    final = decide(patrick, approved, "withdrawn", (400, 409))
    assert "final" in final["message"].lower()
    rejected = decide(alexis, stale, "approved", (400, 409, 500))
    assert "changed" in rejected["message"].lower()
    decide(patrick, stale, "withdrawn")
    print("Authenticated handoff submission, replay, recipient approval, subset refresh, unchanged overnights,"
          " rejected stale acceptance and already-final decisions passed over PostgREST.")

    errand = put(alexis, command({**pending(alexis, siblings[0], day(28), "pickup"),
        "pickupMinute": "720", "replacement": patrick, "location": "Library"}))
    decide(patrick, errand, "approved")
    moving = {**handoff(siblings[:1]), "currentDate": day(28), "occurrenceDate": day(28),
        "occurrenceRefs": json.dumps({siblings[0]: errand["id"]}), "currentMinute": "720",
        "currentLocation": "Library", "start": day(29), "location": "South Library"}
    del moving["source"]
    move = decide(alexis, put(patrick, command(moving)), "approved")
    for caller in [patrick, alexis]:
        assert snapshot(caller)[move["id"]]["payload"]["start"] == day(29)
        legacy = snapshot(caller, compatible=True)[move["id"]]["payload"]
        assert legacy["type"] == "pickup" and "pickupMinute" not in legacy
    print("Old-window clients retained their overnight rules and revision count; both occurrence-aware sessions synced the cross-date move.")

    # Christmas morning starts Alexis's week. Keep the four physical occurrence
    # references, but request the move only for Everett and Julio.
    refs = {}
    for child in siblings:
        cycle = {"pattern": "Alternating weeks", "anchor": december(18), "zoneID": "America/Chicago",
                 "parentA": patrick, "parentB": alexis, "startsWithA": True, "alternateChoiceA": True,
                 "blocks": [], "handoffMinute": 540}
        new_rule = put(patrick, command({**pending(patrick, child, december(18), "cycle"), "cycle": json.dumps(cycle)}))
        refs[child] = decide(alexis, new_rule, "approved")["id"]
    scope_children = [siblings[0], siblings[3]]

    def christmas(children, target, current=25, sender=patrick):
        nights = [{"childID": c, "date": december(n), "current": alexis if target > current else patrick,
                   "proposed": patrick if target > current else alexis}
                  for c in children for n in range(min(current, target), max(current, target))]
        return {**pending(sender, children[0], december(target), "handoff"),
                "currentMinute": "540", "currentActor": alexis, "source": patrick, "destination": alexis,
                "replacement": alexis, "direction": "pickup", "pickupMinute": "540", "handoffZone": "America/Chicago",
                "location": "House", "occurrenceDate": december(25), "currentDate": december(current),
                "child": children[0], "childIDs": json.dumps(children), "overnightChanges": json.dumps(nights),
                "occurrenceRefs": json.dumps({c: refs[c] for c in children})}

    def records_v3(caller):
        return {r["id"]: r for r in rpc("sync_family_window_v3", caller, {**scope, "p_known_version": ""})["records"]}

    def friday_plan():
        return [owners(c, [december(25), december(26), december(27)]) for c in siblings]

    def sunday_pickups():
        return [(d["currentDate"], d.get("currentLocation"), d["currentActor"]) for d in [
            json.loads(sql(f"select tw_private.agreed_handoff('{family}','{c}','2026-12-25','{refs[c]}')")) for c in siblings]]

    initial_plan = [[alexis] * 3 for c in siblings]
    initial_pickups = [(december(25), None, alexis)] * 4
    assert friday_plan() == initial_plan and sunday_pickups() == initial_pickups

    # Failed commands cannot persist either half or consume the version.
    sunday = christmas(scope_children, 27)
    bad = {**sunday, "overnightChanges": json.dumps(json.loads(sunday["overnightChanges"])[1:])}
    bad_cmd = command(bad)
    put(patrick, bad_cmd, (400, 409, 500))
    assert bad_cmd["p_id"] not in records_v3(alexis)
    blocked = put(alexis, overnight(alexis, scope_children[0], december(26), december(26)))
    check_conflict(put(patrick, command(sunday), 409), december(26), blocked["id"])
    decide(alexis, blocked, "withdrawn")
    unrelated = put(alexis, overnight(alexis, siblings[1], december(26), december(26)))

    for target, decision in [(26, "declined"), (27, "withdrawn")]:
        candidate = put(patrick, command(christmas(scope_children, target)))
        assert records_v3(alexis)[candidate["id"]] == candidate and candidate["id"] not in snapshot(alexis)
        decided = decide(alexis if decision == "declined" else patrick, candidate, decision)
        assert records_v3(patrick)[decided["id"]] == records_v3(alexis)[decided["id"]]
        assert friday_plan() == initial_plan and sunday_pickups() == initial_pickups
    decide(alexis, unrelated, "withdrawn")

    # An intervening recurring care boundary prevents an out-of-sequence move.
    crossing = {**sunday, "start": "2027-01-03"}
    # Supply all represented nights so the server evaluates the crossed care boundary.
    nights = [{"date": d, "childID": c, "current": alexis, "proposed": patrick} for c in scope_children
              for d in [december(n) for n in range(25, 32)]]
    crossing["overnightChanges"] = json.dumps(nights)
    issue = put(patrick, command(crossing), (400, 409, 500))
    assert "2027-01-01" in issue["message"] and "pickup" in issue["message"]

    submit = command(christmas(scope_children, 27))
    offer, retry = race(family, lambda: put(patrick, submit), lambda: put(patrick, submit))
    assert retry == offer == records_v3(alexis)[offer["id"]]
    assert friday_plan() == initial_plan and sunday_pickups() == initial_pickups
    assert len(json.loads(offer["payload"]["overnightChanges"])) == 4
    assert offer["id"] not in snapshot(alexis) and offer["id"] not in snapshot(alexis, compatible=True)
    illegal = decide(patrick, offer, "approved", (400, 403, 409))
    assert "actor" in illegal["message"].lower()
    accept = command({**offer["payload"], "status": "approved"}, offer["id"], offer["revision"])
    result, replay = race(family, lambda: put(alexis, accept), lambda: put(alexis, accept))
    assert result == replay == records_v3(patrick)[offer["id"]] == records_v3(alexis)[offer["id"]]
    assert friday_plan() == [[patrick, patrick, alexis], [alexis]*3, [alexis]*3, [patrick, patrick, alexis]]
    assert sunday_pickups() == [(december(27), "House", alexis), initial_pickups[1], initial_pickups[2],
                                (december(27), "House", alexis)]
    for fn in ["sync_family_window_v2", "sync_family_window"]:
        legacy = rpc(fn, alexis, {**scope, "p_known_version": ""}, 426)
        assert "Update TheirWeek" in legacy["message"]
    assert decide(patrick, offer, "withdrawn", (400, 409, 500))["code"] == "40001"

    # Editing the accepted Sunday pickup earlier uses the original Friday
    # occurrence, with the current handoff and current overnight terms.
    earlier = {**christmas(scope_children, 26, current=27, sender=alexis), "currentLocation": "House"}
    move = put(alexis, command(earlier))
    assert move["payload"]["recipient"] == patrick
    decide(patrick, move, "approved")
    assert friday_plan() == [[patrick, alexis, alexis], [alexis]*3, [alexis]*3, [patrick, alexis, alexis]]
    assert sunday_pickups()[0] == (december(26), "House", alexis) == sunday_pickups()[3]
    print("Two authenticated parents verified one combined Christmas request, Friday/Saturday child-scoped changes, "
          "cancelled decisions, exact reservations, crossing restrictions, retries, an earlier move and versioned sync.")

    def restore_friday(sender=patrick):
        return {**christmas(scope_children, 25, current=26, sender=sender), "currentLocation": "House"}

    stale = put(patrick, command(restore_friday()))
    outside = put(patrick, command({**pending(patrick, siblings[1], "2027-01-11", "exception"),
                                   "end": "2027-01-11", "replacement": patrick}))
    decide(alexis, outside, "approved")
    agreed_before = (friday_plan(), sunday_pickups())
    stale_reason = decide(alexis, stale, "approved", (400,409,500))
    assert "changed" in stale_reason["message"].lower() and (friday_plan(), sunday_pickups()) == agreed_before
    assert records_v3(alexis)[stale["id"]]["payload"]["status"] == "pending"
    decide(patrick, stale, "withdrawn")

    pending_move = put(patrick, command(restore_friday()))
    counter = {**christmas(scope_children, 27, current=26, sender=alexis), "currentLocation": "House"}
    revised = put(alexis, command(counter, pending_move["id"], pending_move["revision"]))
    assert revised["id"] == pending_move["id"] and revised["payload"]["recipient"] == patrick
    assert records_v3(patrick)[revised["id"]] == records_v3(alexis)[revised["id"]]
    assert (friday_plan(), sunday_pickups()) == agreed_before
    decide(alexis, revised, "withdrawn")

    racing = put(patrick, command(restore_friday()))
    race_results = race(family, lambda: decide(alexis, racing, "approved", (200,409,500)),
                        lambda: decide(patrick, racing, "withdrawn", (200,409,500)))
    assert sum(r.get("revision") == 2 for r in race_results) == 1
    resolved = records_v3(alexis)[racing["id"]]
    assert resolved == records_v3(patrick)[racing["id"]] and resolved["resolved_at"]
    if resolved["payload"]["status"] == "approved":
        assert friday_plan() == initial_plan
        assert all(row[0] == december(25) for row in sunday_pickups())
    else:
        assert (friday_plan(), sunday_pickups()) == agreed_before

    # A drop-off is driven by its source. Test both a single child and the
    # whole household with the source still distinct from the overnight owner.
    cycle = {"pattern": "Alternating weeks", "anchor": "2027-01-08", "zoneID": "America/Chicago",
             "parentA": patrick, "parentB": alexis, "startsWithA": True, "alternateChoiceA": True,
             "blocks": [], "handoffMinute": 540, "handlingParentID": patrick}
    for child in siblings:
        ref = put(alexis, command({**pending(alexis, child, cycle["anchor"], "cycle"), "cycle": json.dumps(cycle)}))
        refs[child] = decide(patrick, ref, "approved")["id"]
    def dropoff(group):
        transitions = [{"childID": c, "date": "2027-01-15", "current": alexis, "proposed": patrick} for c in group]
        return {**pending(alexis, group[0], "2027-01-16", "handoff"), "direction": "dropoff",
                "occurrenceDate": "2027-01-15", "currentDate": "2027-01-15", "currentMinute": "540",
                "currentActor": patrick, "replacement": patrick, "pickupMinute": "540", "location": "House",
                "source": patrick, "destination": alexis, "handoffZone": "America/Chicago",
                "childIDs": json.dumps(group), "occurrenceRefs": json.dumps({c: refs[c] for c in group}),
                "overnightChanges": json.dumps(transitions)}
    single = put(alexis, command(dropoff(siblings[:1])))
    assert single["payload"]["recipient"] == patrick and len(json.loads(single["payload"]["overnightChanges"])) == 1
    decide(patrick, single, "declined")
    whole = put(alexis, command(dropoff(siblings)))
    assert all(owners(child, ["2027-01-15","2027-01-16"]) == [alexis,alexis] for child in siblings)
    decide(patrick, whole, "approved")
    assert all(owners(child, ["2027-01-15","2027-01-16"]) == [patrick,alexis] for child in siblings)
    print("Combined stale approval, counteroffer, accept/withdraw race, one-child and four-child drop-off checks passed.")

    # Shared January 29 drop-off, with a middle overnight already assigned to
    # Patrick for Julio only. Approved date exceptions on Saturday/Sunday do
    # not introduce an intervening scheduled transport. The request therefore
    # changes two nights for Everett and only Friday for Julio.
    for date, caregiver in [("2027-01-30", patrick), ("2027-01-31", alexis)]:
        exception = {**pending(patrick, siblings[3], date, "exception"), "end": date, "replacement": caregiver}
        decide(alexis, put(patrick, command(exception)), "approved")
    split = {**dropoff(scope_children), "occurrenceDate": "2027-01-29", "currentDate": "2027-01-29",
             "start": "2027-01-31"}
    distinct = [{"childID": siblings[i], "date": date, "current": alexis, "proposed": patrick}
                for i, date in [(0, "2027-01-29"), (0, "2027-01-30"), (3, "2027-01-29")]]
    split["overnightChanges"] = json.dumps(distinct)
    untouched = put(patrick, command({**pending(patrick, siblings[3], "2027-01-30", "exception"),
                                      "end": "2027-01-30", "replacement": alexis}))
    changing = put(alexis, command(split))
    assert json.loads(records_v3(patrick)[changing["id"]]["payload"]["overnightChanges"]) == distinct
    decide(patrick, untouched, "withdrawn")
    decide(patrick, changing, "approved")
    assert all(owners(c, ["2027-01-29", "2027-01-30", "2027-01-31"]) == [patrick, patrick, alexis] for c in scope_children)
    assert all(owners(c, ["2027-01-29", "2027-01-30", "2027-01-31"]) == [alexis, alexis, alexis] for c in siblings[1:3])
    print("Joint drop-off with different overnight effects and a reservation on Julio's unchanged night passed.")
