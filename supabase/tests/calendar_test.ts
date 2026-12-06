import { dayKey, expandCalendar } from "../functions/_shared/calendar.ts";
import { googleEventId } from "../functions/_shared/google-worker.ts";
const P = "aaaaaaaa-aaaa-4000-8000-000000000001",
  Q = "aaaaaaaa-aaaa-4000-8000-000000000002";
Deno.test("background Google calendar preserves weekday rotation and ignores pending custody", () => {
  const records: Parameters<typeof expandCalendar>[0] = [
    { id: "c", kind: "child", payload: { name: "Child" } },
    {
      id: "s",
      kind: "proposal",
      payload: {
        status: "approved",
        child: "c",
        type: "cycle",
        start: "2026-11-21",
        baseRevision: "0",
        cycle: JSON.stringify({
          pattern: "2–2–3",
          anchor: "2026-11-21",
          startsWithA: true,
          parentA: P,
          parentB: Q,
        }),
      },
    },
    {
      id: "x",
      kind: "proposal",
      payload: {
        status: "pending",
        child: "c",
        type: "exception",
        start: "2026-11-21",
        end: "2026-12-10",
        replacement: P,
        baseRevision: "1",
      },
    },
  ];
  const output = expandCalendar(
    records,
    { [P]: "A", [Q]: "B" },
    "America/Chicago",
    "2026-11-21",
    [],
    14,
  );
  if (
    output.get("custody/c/2026-11-21")?.body.summary !== "Child with A" ||
    output.get("custody/c/2026-11-23")?.body.summary !== "Child with B" ||
    output.size !== 14
  ) throw new Error("Rotation mismatch");
});
Deno.test("custody export titles use the child's given name or a role fallback", () => {
  const start = "2026-11-28";
  for (const [profile, expected] of [
    [{ name: "Mary Ann Smith", firstName: "Mary Ann", lastName: "Smith" }, "Mary Ann"],
    [{ name: "Anne-Marie" }, "Anne-Marie"],
    [{ name: "Mary Ann Smith" }, "Child"],
    [{ name: "Smith", lastName: "Smith" }, "Child"],
  ] as [Record<string, string>, string][]) {
    const result = expandCalendar([
      { id: "c", kind: "child", payload: profile },
      { id: "stay", kind: "proposal", payload: {
        type: "exception", status: "approved", start, end: start, child: "c", replacement: P, baseRevision: "1",
      } },
    ], { [P]: "Patrick" }, "America/Chicago", start, [], 1);
    if (result.get("custody/c/" + start)?.body.summary !== expected + " with Patrick") {
      throw new Error("Unexpected generated custody title for " + profile.name);
    }
  }
});

Deno.test("approved Wednesday 2–2–3 exports retain their phase across calendar windows", () => {
  const anchor = "2026-11-25";
  const epoch = Date.parse(anchor + "T00:00:00Z") / 86_400_000;
  for (
    const [startsAtFirstBlock, owners] of [
      [true, "AABBAAABBAABBB"],
      [undefined, "AABBBAABBAAABB"],
    ] as const
  ) {
    const records: Parameters<typeof expandCalendar>[0] = [
      { id: "c", kind: "child", payload: { name: "Child" } },
      {
        id: "s",
        kind: "proposal",
        payload: {
          status: "approved",
          child: "c",
          type: "cycle",
          start: anchor,
          baseRevision: "0",
          cycle: JSON.stringify({
            pattern: "2–2–3",
            anchor,
            startsWithA: true,
            parentA: P,
            parentB: Q,
            startsAtFirstBlock,
          }),
        },
      },
    ];
    for (const offset of [0, 4]) {
      const output = expandCalendar(
        records,
        { [P]: "A", [Q]: "B" },
        "America/Chicago",
        dayKey(epoch + offset),
        [],
        14,
      );
      for (let index = offset; index < offset + 14; index++) {
        const date = dayKey(epoch + index);
        const expected = "Child with " + owners[index % 14];
        if (output.get("custody/c/" + date)?.body.summary !== expected) {
          throw new Error(
            "Unexpected owner for " + date + ", expected " + expected,
          );
        }
      }
    }
  }
});
Deno.test("timed events resolve spring gaps to next valid time and fall overlaps to first instant", () => {
  const event = (
    date: string,
    minute: number,
  ) => [{
    id: "e",
    kind: "event",
    payload: {
      date,
      minute: String(minute),
      endMinute: String(minute + 60),
      title: "Handoff",
      allDay: "false",
    },
  }];
  const spring = expandCalendar(
    event("2026-03-08", 150),
    {},
    "America/Chicago",
    "2026-03-08",
    [],
    1,
  );
  const autumn = expandCalendar(
    event("2026-11-01", 90),
    {},
    "America/Chicago",
    "2026-11-01",
    [],
    1,
  );
  if (
    spring.get("event/e2026-03-08")?.body.start.dateTime !==
      "2026-03-08T08:00:00Z" ||
    autumn.get("event/e2026-11-01")?.body.start.dateTime !==
      "2026-11-01T06:30:00Z"
  ) throw new Error("Unexpected DST instant");
});

Deno.test("initial pickup and later handoffs use separate approved minutes", () => {
  const records: Parameters<typeof expandCalendar>[0] = [
    { id: "c", kind: "child", payload: { name: "Child" } },
    {
      id: "s",
      kind: "proposal",
      payload: {
        status: "approved",
        child: "c",
        type: "cycle",
        start: "2026-11-25",
        baseRevision: "1",
      },
    },
  ];
  const cycle = {
    pattern: "2–2–3",
    anchor: "2026-11-25",
    startsAtFirstBlock: true,
    startsWithA: true,
    parentA: P,
    parentB: Q,
    handoffMinute: 540,
  };
  function expand(pickup?: number) {
    records[1].payload.cycle = JSON.stringify({
      ...cycle,
      initialPickupMinute: pickup,
    });
    return expandCalendar(
      records,
      { [P]: "A", [Q]: "B" },
      "America/Chicago",
      cycle.anchor,
      [],
      15,
    );
  }
  const first = "custody/c/2026-11-25", transfer = "custody/c/2026-11-27";
  const regular = expand();
  if (
    regular.get(first)?.body.start.date !== cycle.anchor ||
    regular.get(transfer)?.body.start.dateTime !== "2026-11-27T15:00:00Z" ||
    regular.get(transfer)?.body.summary !== "Handoff · Child with B"
  ) {
    throw new Error("Recurring handoff did not follow an actual transfer");
  }
  for (
    const [pickup, instant] of [[480, "2026-11-25T14:00:00Z"], [
      0,
      "2026-11-25T06:00:00Z",
    ]] as const
  ) {
    const explicit = expand(pickup);
    if (
      explicit.get(first)?.body.start.dateTime !== instant ||
      explicit.get(first)?.body.summary !== "Pickup · Child with A" ||
      explicit.get(transfer)?.body.start.dateTime !==
        regular.get(transfer)?.body.start.dateTime ||
      [...explicit.values()].filter((v) =>
          v.body.summary.startsWith("Pickup · ")
        ).length !== 1
    ) {
      throw new Error(
        "Initial pickup was lost, repeated, or changed a later handoff",
      );
    }
  }
  records.push({
    id: "old",
    kind: "proposal",
    payload: {
      status: "approved",
      child: "c",
      type: "exception",
      start: "2026-11-23",
      end: "2026-11-24",
      baseRevision: "0",
      replacement: Q,
    },
  });
  if (
    expand().get(first)?.body.summary !== "Handoff · Child with A" ||
    expand(480).get(first)?.body.start.dateTime !== "2026-11-25T14:00:00Z"
  ) {
    throw new Error(
      "Previously agreed custody was lost at the new cycle boundary",
    );
  }
});
Deno.test("moved events preserve occurrence identity; provider keys are RFC UUIDv5 hex", async () => {
  const event = {
    id: "a",
    kind: "event",
    payload: {
      title: "Pickup",
      date: "2026-04-05",
      originalDate: "2026-03-30",
      allDay: "true",
    },
  };
  const rows = expandCalendar(
    [event],
    {},
    "America/Chicago",
    "2026-04-05",
    [],
    1,
  );
  if (rows.get("event/a2026-03-30")?.day !== "2026-04-05") {
    throw new Error("Lost nominal occurrence");
  }
  const stable = await googleEventId(
    "6ba7b810-9dad-11d1-80b4-00c04fd430c8",
    "www.example.com",
  );
  if (stable !== "2ed6657de927568b95e12665a8aea6a2") {
    throw new Error("Unexpected UUIDv5");
  }
});

Deno.test("school breaks use one occurrence with an exclusive export end across a recurring week", () => {
  const result = expandCalendar(
    [{
      id: "break",
      kind: "event",
      payload: {
        title: "School break",
        date: "2026-11-25",
        endDate: "2026-11-27",
        repeat: "weekly",
        allDay: "true",
      },
    }],
    {},
    "America/Chicago",
    "2026-12-03",
    [],
    1,
  );
  const event = result.get("event/break2026-12-02");
  if (
    result.size !== 1 || event?.body.start.date !== "2026-12-02" ||
    event.body.end.date !== "2026-12-05"
  ) {
    throw new Error(
      "The active three-day occurrence must keep its start and cover Friday",
    );
  }
});

Deno.test("a multi-child event exports once across midnight, preserving occurrence identity and local end time", () => {
  const record = {
    id: "concert",
    kind: "event",
    payload: {
      title: "Concert",
      date: "2026-10-31",
      endDate: "2026-11-01",
      minute: "900",
      endMinute: "540",
      allDay: "false",
      repeat: "weekly",
      childIDs: JSON.stringify(["everett", "avery"]),
      location: "Private family location",
      responsibleAdultID: Q,
    },
  };
  const output = expandCalendar(
    [record],
    {},
    "America/Chicago",
    "2026-11-01",
    [],
    1,
  );
  const first = output.get("event/concert2026-10-31")?.body;
  if (
    output.size !== 1 || first?.start.dateTime !== "2026-10-31T20:00:00Z" ||
    first.end.dateTime !== "2026-11-01T15:00:00Z" ||
    JSON.stringify(first).includes("Private family location") ||
    JSON.stringify(first).includes(Q)
  ) {
    throw new Error(
      "Multi-child export lost the DST-spanning interval or leaked app metadata",
    );
  }
  record.payload.endMinute = "0";
  if (
    expandCalendar([record], {}, "America/Chicago", "2026-11-08", [], 1)
      .size !== 0
  ) {
    throw new Error(
      "A timed event ending at midnight extended into the next day's window",
    );
  }
  const next = expandCalendar(
    [record],
    {},
    "America/Chicago",
    "2026-11-07",
    [],
    1,
  ).get("event/concert2026-11-07");
  if (next?.body.end.dateTime !== "2026-11-08T06:00:00Z") {
    throw new Error("Weekly timed end date was lost");
  }
});

Deno.test("a weekly timed event ends exclusively when Santiago skips midnight", () => {
  const record = {
    id: "visit",
    kind: "event",
    payload: {
      title: "Family visit",
      date: "2026-09-05",
      endDate: "2026-09-06",
      minute: "1320",
      endMinute: "30",
      allDay: "false",
      repeat: "weekly",
    },
  };
  const window = (day: string) => expandCalendar([record], {}, "America/Santiago", day, [], 1);
  if (window("2026-09-06").size !== 0) throw new Error("Export occupied the exclusive end date");
  const next = window("2026-09-13").get("event/visit2026-09-12");
  if (next?.body.end.dateTime !== "2026-09-13T03:30:00Z") {
    throw new Error("The following weekly end must keep its recorded local time");
  }
});

Deno.test("sibling swaps export each approved night and preserve the rotation between nights", () => {
  const names = ["Everett", "Avery", "Riley"];
  const records = names.flatMap((
    name,
  ): Parameters<typeof expandCalendar>[0] => [
    { id: name, kind: "child", payload: { name } },
    {
      id: name + "-schedule",
      kind: "proposal",
      payload: {
        type: "cycle",
        status: "approved",
        child: name,
        start: "2026-11-01",
        baseRevision: "0",
        cycle: JSON.stringify({
          pattern: "Alternating weeks",
          anchor: "2026-11-01",
          startsWithA: true,
          parentA: P,
          parentB: Q,
          handoffMinute: 480,
        }),
      },
    },
  ]);
  const swap = {
    id: "swap",
    kind: "proposal",
    payload: {
      type: "swap",
      status: "pending",
      baseRevision: "3",
      child: "Everett",
      childIDs: JSON.stringify(["Everett", "Avery"]),
      start: "2026-11-04",
      replacement: Q,
      returnNight: "2026-11-12",
      returnReplacement: P,
    },
  };
  records.push(swap);
  for (const status of ["pending", "approved"]) {
    swap.payload.status = status;
    const output = expandCalendar(
      records,
      { [P]: "Mom", [Q]: "Dad" },
      "America/Chicago",
      "2026-11-01",
      [],
      14,
    );
    for (const name of names) {
      const included = name !== "Riley" && status === "approved";
      for (
        const [date, parent] of [
          ["2026-11-04", included ? "Dad" : "Mom"],
          ["2026-11-05", "Mom"],
          ["2026-11-11", "Dad"],
          ["2026-11-12", included ? "Mom" : "Dad"],
        ]
      ) {
        const body = output.get("custody/" + name + "/" + date)?.body;
        if (!body?.summary.endsWith(name + " with " + parent)) {
          throw new Error(name + " " + date);
        }
        if (
          included && ["2026-11-04", "2026-11-12"].includes(date) &&
          body.start.dateTime !== date + "T14:00:00Z"
        ) throw new Error("Missing transfer " + date);
      }
    }
  }
  Object.assign(swap.payload, {
    firstNights: JSON.stringify(["2026-11-04", "2026-11-18", "2026-12-02"]),
    returnNights: JSON.stringify(["2026-11-12", "2026-12-08"]),
  });
  const output = expandCalendar(
    records,
    { [P]: "Mom", [Q]: "Dad" },
    "America/Chicago",
    "2026-11-01",
    [],
    50,
  );
  for (const name of names) {
    for (
      const [date, original, proposed] of [
        ["2026-11-04", "Mom", "Dad"],
        ["2026-11-12", "Dad", "Mom"],
        ["2026-11-18", "Mom", "Dad"],
        ["2026-12-01", "Mom", "Mom"],
        ["2026-12-02", "Mom", "Dad"],
        ["2026-12-08", "Dad", "Mom"],
      ]
    ) {
      const expected = `${name} with ${name === "Riley" ? original : proposed}`;
      if (
        !output.get(`custody/${name}/${date}`)?.body.summary.endsWith(expected)
      ) {
        throw new Error(`${date} expected ${expected}`);
      }
    }
  }
});

Deno.test("only an approved pickup changes its date's export while preserving the overnight caregiver", () => {
  const records: Parameters<typeof expandCalendar>[0] = [
    { id: "c", kind: "child", payload: { name: "Everett" } },
    { id: "s", kind: "proposal", payload: { type: "exception", status: "approved", start: "2026-12-11",
      end: "2026-12-12", child: "c", replacement: P, baseRevision: "1" } },
    { id: "p", kind: "proposal", payload: { type: "pickup", status: "pending", start: "2026-12-12",
      child: "c", replacement: Q, pickupMinute: "540", baseRevision: "2" } },
  ];
  const expand = () => expandCalendar(records, { [P]: "Patrick", [Q]: "Alexis" },
    "America/Chicago", "2026-12-11", [], 2);
  const key = "custody/c/2026-12-12";
  if (expand().get(key)?.body.summary !== "Everett with Patrick") throw new Error("Pending pickup changed export");
  records[2].payload.status = "approved";
  const result = expand();
  if (result.get(key)?.body.summary !== "Pickup by Alexis · Everett with Patrick" ||
      result.get(key)?.body.start.dateTime !== "2026-12-12T15:00:00Z" ||
      result.get("custody/c/2026-12-11")?.body.summary !== "Everett with Patrick") {
    throw new Error("Approved pickup did not preserve its time, date and caregiver");
  }
});

Deno.test("accepted handoff subsets preserve overnight exports and a moved independent pickup keeps its mapping", () => {
  const cycle = JSON.stringify({ pattern: "Alternating weeks", anchor: "2026-11-20", startsWithA: true,
    parentA: Q, parentB: P, handoffMinute: 540, zoneID: "America/Chicago" });
  const records: Parameters<typeof expandCalendar>[0] = ["Everett", "Elijah", "Jordon", "Julio"].flatMap((name, i) =>
    [{ id: "c" + i, kind: "child", payload: { name } },
     { id: "s" + i, kind: "proposal", payload: { type: "cycle", status: "approved", start: "2026-11-20",
         baseRevision: String(i), cycle, child: "c" + i } }] as Parameters<typeof expandCalendar>[0]);
  const change = { id: "h", kind: "proposal", payload: { type: "handoff", status: "pending", occurrenceRefs: '{"c0":"s0","c1":"s1"}',
    start: "2026-11-27", occurrenceDate: "2026-11-27", handoffZone: "America/Chicago", source: Q, destination: P,
    replacement: P, direction: "pickup", pickupMinute: "600", baseRevision: "4" } };
  records.push(change);
  const expand = () => expandCalendar(records, { [P]: "Patrick", [Q]: "Alexis", m: "Morgan" }, "America/Chicago", "2026-11-26", [], 5);
  const stamp = (i: number) => expand().get("custody/c" + i + "/2026-11-27")?.body.start.dateTime;
  if (stamp(0) !== "2026-11-27T15:00:00Z") throw new Error("Pending handoff modified export");
  change.payload.status = "approved";
  if (stamp(0) !== "2026-11-27T16:00:00Z" || stamp(1) !== stamp(0) ||
      stamp(2) !== "2026-11-27T15:00:00Z" || stamp(3) !== stamp(2)) throw new Error("Wrong pickup time or child scope");
  records.push({ id: "errand", kind: "proposal", payload: { type: "pickup", status: "approved", child: "c0",
    start: "2026-11-28", pickupMinute: "720", replacement: Q, baseRevision: "5" } });
  records.push({ id: "moved", kind: "proposal", payload: { type: "handoff", status: "approved",
    occurrenceRefs: '{"c0":"errand"}', start: "2026-11-29", occurrenceDate: "2026-11-28", destination: P,
    replacement: "m", direction: "pickup", pickupMinute: "620", handoffZone: "America/Chicago", baseRevision: "6" } });
  const events = expand();
  const moved = events.get("custody/c0/2026-11-28");
  if (moved?.body.start.dateTime !== "2026-11-29T16:20:00Z" || moved.body.summary !== "Pickup by Morgan · Everett with Patrick" ||
      events.get("overnight/c0/2026-11-28")?.body.start.date !== "2026-11-28" ||
      events.get("custody/c0/2026-11-29")?.body.start.date !== "2026-11-29") throw new Error("Move lost mapping or overnight");
});

Deno.test("combined pickup and overnight approval keeps its transport mapping and changes only the selected nights", () => {
  const cycle = JSON.stringify({ pattern: "Alternating weeks", anchor: "2026-12-18", startsWithA: true,
    parentA: P, parentB: Q, handoffMinute: 540, zoneID: "America/Chicago" });
  const records: Parameters<typeof expandCalendar>[0] = ["Everett", "Elijah", "Jordon", "Julio"].flatMap((name, i) =>
    [{ id: "c" + i, kind: "child", payload: { name } },
     { id: "s" + i, kind: "proposal", payload: { type: "cycle", status: "approved", start: "2026-12-18",
       baseRevision: String(i), child: "c" + i, cycle } }] as Parameters<typeof expandCalendar>[0]);
  const nights = ["c0", "c3"].flatMap(childID => ["2026-12-25", "2026-12-26"].map(date =>
    ({ childID, date, current: Q, proposed: P })));
  const p = { type: "handoff", status: "pending", occurrenceRefs: '{"c0":"s0","c3":"s3"}',
    occurrenceDate: "2026-12-25", start: "2026-12-27", source: P, destination: Q, replacement: Q,
    direction: "pickup", pickupMinute: "540", handoffZone: "America/Chicago", baseRevision: "4",
    overnightChanges: JSON.stringify(nights) };
  records.push({ id: "proposal", kind: "proposal", payload: p });
  const expand = () => expandCalendar(records, { [P]: "Patrick", [Q]: "Alexis" }, "America/Chicago", "2026-12-24", [], 5);
  if (expand().get("custody/c0/2026-12-25")?.body.start.dateTime !== "2026-12-25T15:00:00Z") throw new Error("Pending changed the export");
  p.status = "approved";
  const accepted = expand();
  for (const [i, name] of ["Everett", "Elijah", "Jordon", "Julio"].entries()) {
    const selected = i === 0 || i === 3;
    const handoff = accepted.get("custody/c" + i + "/2026-12-25")?.body;
    const saturday = accepted.get("custody/c" + i + "/2026-12-26")?.body;
    const sunday = accepted.get("custody/c" + i + "/2026-12-27")?.body;
    if (handoff?.start.dateTime !== (selected ? "2026-12-27" : "2026-12-25") + "T15:00:00Z" ||
      saturday?.summary !== name + " with " + (selected ? "Patrick" : "Alexis") || sunday?.summary !== name + " with Alexis") {
      throw new Error("Wrong handoff mapping or overnight for " + name);
    }
    if (selected && (handoff.summary !== "Pickup by Alexis · " + name + " with Alexis" ||
        accepted.get("overnight/c" + i + "/2026-12-25")?.body.summary !== name + " with Patrick")) {
      throw new Error("Moved pickup and Friday night need their own dates and labels");
    }
  }
});

Deno.test("standalone overnight exports use reviewed moves, additions and removals only for the selected child", () => {
  const cycle = JSON.stringify({
    pattern: "2–2–3",
    anchor: "2027-01-11",
    startsAtFirstBlock: true,
    startsWithA: true,
    parentA: P,
    parentB: Q,
    handoffMinute: 540,
    zoneID: "America/Chicago",
    blocks: [],
  });
  const records: Parameters<typeof expandCalendar>[0] = ["Everett", "Elijah"].flatMap((name) =>
    [{ id: name, kind: "child", payload: { name } }, {
      id: "r" + name,
      kind: "proposal",
      payload: {
        type: "cycle",
        child: name,
        cycle,
        status: "approved",
        baseRevision: "1",
        start: "2027-01-11",
      },
    }] as Parameters<typeof expandCalendar>[0]
  );
  const term = (d: number, source: string, destination: string) => ({
    anchor: "2027-01-" + d,
    date: "2027-01-" + d,
    reference: "rEverett",
    source,
    destination,
    actor: destination,
    direction: "pickup",
    zone: "America/Chicago",
    minute: 540,
    location: "Library",
  });
  const friday = term(22, P, Q), monday = term(25, Q, P);
  const sunday = term(24, P, Q), saturday = term(23, Q, P);
  const expand = (selected: number[], changes: { current?: typeof friday; proposed?: typeof friday }[]) => {
    const p = {
      type: "overnight",
      status: "approved",
      baseRevision: "4",
      child: "Everett",
      replacement: P,
      overnightChanges: JSON.stringify(
        selected.map((day) => ({ date: "2027-01-" + day, childID: "Everett", current: Q, proposed: P })),
      ),
      handoffChanges: JSON.stringify(changes.map((x) => ({ childID: "Everett", ...x }))),
    };
    const events = expandCalendar(
      [...records, { id: "change", kind: "proposal", payload: p }],
      { [P]: "Patrick", [Q]: "Alexis" },
      "America/Chicago",
      "2027-01-20",
      [],
      8,
    );
    if (events.get("custody/Elijah/2027-01-22")?.body.start.dateTime !== "2027-01-22T15:00:00Z") {
      throw new Error("Excluded child lost original pickup");
    }
    return (d: number) => events.get("custody/Everett/2027-01-" + d)?.body;
  };
  for (const last of [22, 23]) {
    const fridayMoved = expand(last === 22 ? [22] : [22, 23], [{
      current: friday,
      proposed: { ...friday, date: "2027-01-" + (last + 1) },
    }])(22);
    if (
      fridayMoved?.start.dateTime !== "2027-01-" + (last + 1) + "T15:00:00Z"
    ) {
      throw new Error("Moved pickup lost its agreed time");
    }
  }
  const added = expand([23], [{ proposed: saturday }, { proposed: sunday }]);
  for (const d of [22, 23, 24, 25]) {
    if (added(d)?.start.dateTime !== "2027-01-" + d + "T15:00:00Z") throw new Error("Expected pickup on " + d);
  }
  const removed = expand([22, 23, 24], [{ current: friday }, { current: monday }]);
  for (const d of [22, 23, 24, 25]) {
    if (removed(d)?.start.date !== "2027-01-" + d || removed(d)?.summary !== "Everett with Patrick") {
      throw new Error("Unexpected handoff or overnight on " + d);
    }
  }
});
