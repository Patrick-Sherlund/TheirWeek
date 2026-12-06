import { Temporal } from "npm:@js-temporal/polyfill@0.5.1";

type Dict = Record<string, string>;
type Item = { id: string; kind: string; payload: Dict };

function childGivenName(profile: Dict): string {
  const given = profile.firstName?.trim();
  const legacy = profile.name?.trim();
  const name = given || (legacy && !/\s/u.test(legacy) && legacy !== profile.lastName?.trim() ? legacy : "");
  return /\p{L}/u.test(name) && !/[@\p{Cc}]|:\/\/|^(?:you|me)(?:\s|$)/iu.test(name) &&
      !/^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/iu.test(name)
    ? name
    : "Child";
}
type EventValue = {
  title: string;
  date: string;
  endDate?: string;
  minute: number;
  endMinute: number;
  allDay: boolean;
  weekly: boolean;
  zone?: string;
};
type Cycle = {
  pattern: string;
  anchor: string;
  parentA: string;
  parentB: string;
  startsWithA: boolean;
  startsAtFirstBlock?: boolean;
  alternateChoiceA: boolean;
  handoffMinute?: number;
  handlingParentID?: string;
  initialPickupMinute?: number;
  blocks: { days: number; firstParent: boolean }[];
};
export type CalendarBody = {
  summary: string;
  start: { date?: string; dateTime?: string; timeZone?: string };
  end: { date?: string; dateTime?: string; timeZone?: string };
};
export type Mapping = {
  key: string;
  event_id: string;
  day: string;
  fingerprint: string | null;
  checked_at: string | null;
};
const dayms = 86400000;
function epoch(key: string) {
  return Date.parse(key + "T00:00:00Z") / dayms;
}
export function dayKey(n: number) {
  return new Date(n * dayms).toISOString().slice(0, 10);
}
function mondayIndex(n: number) {
  return ((n + 3) % 7 + 7) % 7;
}
function holder(c: Cycle, day: number) {
  const start = epoch(c.anchor),
    delta = day - start,
    weekday = mondayIndex(start),
    position = (weekday + delta) % 14;
  if (delta < 0) return null;
  let first: boolean;
  if (c.pattern === "Alternating weeks") {
    first = (Math.floor(delta / 7) % 2 === 0) === c.startsWithA;
  } else if (c.pattern === "2–2–3") {
    const a = (p: number) => ((p % 7 < 2 || p % 7 >= 4) === (p < 7));
    const phase = c.startsAtFirstBlock === true ? 0 : weekday;
    first = (a((phase + delta) % 14) === a(phase)) === c.startsWithA;
  } else if (c.pattern === "2–2–5–5") {
    const monday = weekday < 2
      ? c.startsWithA
      : weekday < 4
      ? !c.startsWithA
      : c.alternateChoiceA;
    const weekend = weekday >= 4 ? c.startsWithA : c.alternateChoiceA;
    first = position % 7 < 2
      ? monday
      : position % 7 < 4
      ? !monday
      : (position < 7) === weekend;
  } else {
    let slot = delta % c.blocks.reduce((n, b) => n + b.days, 0);
    for (const block of c.blocks) {
      if (slot < block.days) return block.firstParent ? c.parentA : c.parentB;
      slot -= block.days;
    }
    return null;
  }
  return first ? c.parentA : c.parentB;
}
function wallInstant(date: string, minute: number, zone: string) {
  let wall = Temporal.PlainDate.from(date).toPlainDateTime().add({
    minutes: minute,
  });
  // First repeated instant in fall. For a spring gap, match Swift's .nextTime (03:00 for a missing 02:30).
  for (let i = 0; i <= 1440; i++) {
    const local = wall.toZonedDateTime(zone, { disambiguation: "earlier" });
    if (local.toPlainDateTime().equals(wall)) {
      return local.toInstant().toString();
    }
    wall = wall.add({ minutes: 1 });
  }
  throw new Error("Unsupported calendar zone transition");
}
function durationDays(v: EventValue) {
  if (!v.endDate) return 0;
  const end = epoch(v.endDate), start = epoch(v.date);
  return Number.isFinite(end) && dayKey(end) === v.endDate && end > start
    ? end - start
    : 0;
}

function overlapsWindow(v: EventValue, first: number, end: number, zone: string) {
  const start = epoch(v.date), last = start + durationDays(v);
  if (start >= end || last < first) return false;
  if (v.allDay || start >= first || last > first) return true;
  // Only an end on the first date of the window can touch its exclusive boundary.
  // In some zones that local date begins at 01:00.
  const boundary = dayKey(first);
  return wallInstant(boundary, v.endMinute, zone) !== wallInstant(boundary, 0, zone);
}

function body(v: EventValue, zone: string): CalendarBody {
  if (v.allDay) {
    return {
      summary: v.title,
      start: { date: v.date },
      end: { date: dayKey(epoch(v.date) + durationDays(v) + 1) },
    };
  }
  const start = wallInstant(v.date, v.minute, zone);
  let end = wallInstant(
    dayKey(epoch(v.date) + durationDays(v)),
    v.endMinute,
    zone,
  );
  if (Date.parse(end) <= Date.parse(start)) {
    end = new Date(Date.parse(start) + 60000).toISOString();
  }
  return {
    summary: v.title,
    start: { dateTime: start, timeZone: zone },
    end: { dateTime: end, timeZone: zone },
  };
}
function ordinary(v: Dict): EventValue {
  return {
    title: v.title,
    date: v.date,
    endDate: v.endDate,
    minute: Number(v.minute ?? 540),
    endMinute: Number(v.endMinute ?? 600),
    allDay: v.allDay !== "false",
    weekly: v.repeat === "weekly",
  };
}
function override(text: string): EventValue | null {
  if (text === "deleted") return null;
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}
export function expandCalendar(
  records: Item[],
  members: Dict,
  zone: string,
  today: string,
  maps: Mapping[],
  horizon = 365,
) {
  const first = epoch(today), end = first + horizon;
  const days = new Set<number>(
    Array.from({ length: horizon }, (_, i) => first + i),
  );
  const mapped = new Set(maps.map((m) => m.key));
  for (const m of maps) days.add(epoch(m.day));
  const events = records.filter((r) => r.kind === "event");
  // Include moved occurrences and ranges already in progress at the start of the window.
  const includeStart = (v: EventValue, series: boolean) => {
    const start = epoch(v.date);
    days.add(start);
    const duration = durationDays(v);
    if (series && v.weekly && duration > 0) {
      const firstOffset = Math.max(
        0,
        Math.ceil((first - duration - start) / 7) * 7,
      );
      for (let d = start + firstOffset; d < first; d += 7) days.add(d);
    }
  };
  for (const r of events) {
    for (const [k, v] of Object.entries(r.payload)) {
      if (k === "date") includeStart(ordinary(r.payload), true);
      else if (k.startsWith("one.") || k.startsWith("after.")) {
        const changed = override(v);
        if (changed) includeStart(changed, k.startsWith("after."));
      }
    }
  }
  const children = records.filter((r) => r.kind === "child");
  const approved = records.filter((r) => r.kind === "proposal" && r.payload.status === "approved");
  type Transfer = {
    anchor: string;
    reference: string;
    date: string;
    source?: string;
    destination: string;
    direction: string;
    actor: string;
    zone: string;
    minute?: number;
  };
  const standalone = new Map<string, { proposed?: Transfer; revision: number }>();
  const standaloneKeys = new Map<string, Set<string>>();
  const handoffChanges = new Map<string, Dict>();
  const overnightChanges = new Map<string, { owner: string; revision: number }>();
  for (const { payload: p } of approved.filter((r) => ["handoff", "overnight"].includes(r.payload.type))) {
    if (p.overnightChanges) {
      const revision = Number(p.baseRevision);
      const nights: { childID: string; date: string; proposed: string }[] = JSON.parse(p.overnightChanges);
      for (const night of nights) {
        const key = night.childID + "/" + night.date;
        if (revision > (overnightChanges.get(key)?.revision ?? -1)) {
          overnightChanges.set(key, { owner: night.proposed, revision });
        }
      }
    }
    if (p.type === "overnight") {
      const effects: { childID: string; current?: Transfer; proposed?: Transfer }[] = JSON.parse(p.handoffChanges);
      for (const effect of effects) {
        const term = effect.proposed ?? effect.current!;
        const key = [effect.childID, term.anchor, term.reference].join("/");
        days.add(epoch(term.anchor));
        const childDate = effect.childID + "/" + term.anchor;
        if (!standaloneKeys.has(childDate)) standaloneKeys.set(childDate, new Set());
        standaloneKeys.get(childDate)!.add(term.reference);
        const revision = Number(p.baseRevision);
        if (revision > (standalone.get(key)?.revision ?? -1)) standalone.set(key, { proposed: effect.proposed, revision });
      }
      continue;
    }
    const refs: Record<string, string> = JSON.parse(p.occurrenceRefs);
    days.add(epoch(p.occurrenceDate));
    for (const [child, ref] of Object.entries(refs)) {
      const k = [child, p.occurrenceDate, ref].join("/");
      if (Number(handoffChanges.get(k)?.baseRevision ?? -1) < Number(p.baseRevision)) handoffChanges.set(k, p);
    }
  }
  const pickups = new Map<string, Item>();
  for (const item of approved.filter((r) => r.payload.type === "pickup")) {
    const p = item.payload;
    const ids: string[] = p.childIDs ? JSON.parse(p.childIDs) : [p.child];
    for (const id of ids) {
      const key = id + "/" + p.start;
      const prior = pickups.get(key);
      if (!prior || Number(p.baseRevision) > Number(prior.payload.baseRevision)) pickups.set(key, item);
    }
  }
  const rules = approved.filter((r) => ["cycle", "swap", "exception"].includes(r.payload.type))
    .sort((a, b) =>
      Number(b.payload.baseRevision) - Number(a.payload.baseRevision)
    ).flatMap(({ id, payload: p }) => {
      if (p.type === "swap") {
        const children: string[] = JSON.parse(p.childIDs);
        const taking: string[] = p.firstNights
          ? JSON.parse(p.firstNights)
          : [p.start];
        const giving: string[] = p.returnNights
          ? JSON.parse(p.returnNights)
          : [p.returnNight];
        return [
          ...taking.map((night) => ({
            id, children,
            p: { ...p, start: night, end: night },
            c: null,
          })),
          ...giving.map((night) => ({
            id, children,
            p: {
              ...p,
              start: night,
              end: night,
              replacement: p.returnReplacement,
            },
            c: null,
          })),
        ];
      }
      return [{
        id, children: [p.child],
        p,
        c: p.cycle ? JSON.parse(p.cycle) as Cycle : null,
      }];
    });
  const result = new Map<string, { day: string; body: CalendarBody }>();
  const put = (k: string, v: EventValue) => {
    if (mapped.has(k) || overlapsWindow(v, first, end, v.zone ?? zone)) {
      result.set(k, { day: v.date, body: body(v, v.zone ?? zone) });
    }
  };
  const custody = (child: string, d: number) => {
    const date = dayKey(d);
    const rule = rules.find(({ children, p }) =>
      children.includes(child) && p.start <= date &&
      (p.type === "cycle" || p.end >= date)
    );
    if (!rule) return null;
    const cycle = rule.p.type === "swap"
      ? rules.find(({ children, c }) =>
        children.includes(child) && c && c.anchor <= date
      )?.c
      : rule.c;
    const user = rule.c ? holder(rule.c, d) : rule.p.replacement;
    return {
      user, ruleID: rule.id, revision: Number(rule.p.baseRevision), actor: cycle?.handlingParentID ?? user,
      recurringMinute: cycle?.handoffMinute,
      pickupMinute: cycle?.anchor === date && holder(cycle, d) === user
        ? cycle.initialPickupMinute
        : undefined,
    };
  };
  const nightOwner = (child: string, date: string, structural: ReturnType<typeof custody>) => {
    const edit = overnightChanges.get(child + "/" + date);
    return edit && edit.revision > (structural?.revision ?? -1) ? edit.owner : structural?.user;
  };
  for (const d of days) {
    if (!Number.isFinite(d)) continue;
    const date = dayKey(d);
    for (const child of children) {
      const value = custody(child.id, d);
      const pickup = pickups.get(child.id + "/" + date);
      const key = "custody/" + child.id + "/" + date;
      const childName = childGivenName(child.payload);
      const owner = nightOwner(child.id, date, value);
      const overnight = owner ? childName + " with " + (members[owner] || "Parent") : childName;
      const wholeDay: EventValue = { title: overnight, date, allDay: true, minute: 0, endMinute: 0, weekly: false };
      function changed(ref: string, source: string | null, destination: string, direction: string, mapping: string) {
        const id = [child.id, date, ref].join("/");
        const standaloneEdit = standalone.get(id);
        let p = handoffChanges.get(id);
        if (standaloneEdit && standaloneEdit.revision >= (value?.revision ?? 0)) {
          const term = standaloneEdit.proposed;
          if (!term) {
            if (mapping === key) put(key, wholeDay);
            return true;
          }
          source = term.source ?? null;
          destination = term.destination;
          direction = term.direction;
          if (!p || Number(p.baseRevision) <= standaloneEdit.revision) {
            p = {
              start: term.date, destination, direction, replacement: term.actor, handoffZone: term.zone,
              ...(source ? { source } : {}),
              ...(term.minute == null ? {} : { pickupMinute: String(term.minute) }),
            };
          }
        }
        if (!p || p.destination !== destination || (p.source ?? null) !== source || p.direction !== direction) return false;
        const minute = Number(p.pickupMinute ?? 0);
        const name = members[p.replacement] || "Caregiver";
        const targetOwner = nightOwner(child.id, p.start, custody(child.id, epoch(p.start)));
        const targetNight = targetOwner ? childName + " with " + (members[targetOwner] || "Parent") : childName;
        put(mapping, { title: (direction === "dropoff" ? "Drop-off by " : "Pickup by ") + name + " · " + targetNight,
          date: p.start, zone: p.handoffZone, minute, endMinute: Math.min(minute + 1, 1440), allDay: p.pickupMinute == null, weekly: false });
        if (p.start !== date && value?.user) put("overnight/" + child.id + "/" + date, wholeDay);
        return true;
      }
      if (pickup) {
        const p = pickup.payload;
        if (!changed(pickup.id, null, owner ?? p.replacement, "pickup", key)) {
          const minute = Number(p.pickupMinute);
          put(key, { ...wholeDay, title: "Pickup by " + (members[p.replacement] || "Parent") + " · " + overnight,
            allDay: false, minute, endMinute: Math.min(minute + 1, 1440) });
        }
      }
      if (!value?.user) continue;
      const previous = custody(child.id, d - 1)?.user;
      const source = previous && previous !== value.user ? previous : null;
      const transferMinute = source ? value.recurringMinute : undefined;
      const minute = value.pickupMinute ?? transferMinute;
      // An addition can use the recurring transport agreement even when an
      // accepted one-night exception supplied the overnight on its anchor.
      let hasStandaloneTransfer = false;
      for (const ref of standaloneKeys.get(child.id + "/" + date) ?? []) {
        if (ref === value.ruleID) continue;
        const edit = standalone.get([child.id, date, ref].join("/"))!;
        if (edit.revision < value.revision || !edit.proposed) continue;
        const term = edit.proposed;
        const mapping = pickup || hasStandaloneTransfer ? ["handoff", child.id, date, ref].join("/") : key;
        if (changed(ref, term.source ?? null, term.destination, term.direction, mapping)) {
          hasStandaloneTransfer = true;
        }
      }
      const scheduledKey = pickup || hasStandaloneTransfer ? "handoff/" + child.id + "/" + date + "/" + value.ruleID : key;
      if ((source || value.pickupMinute != null || standalone.has([child.id, date, value.ruleID].join("/"))) && changed(value.ruleID, source, value.user,
          source === value.actor ? "dropoff" : "pickup", scheduledKey)) continue;
      if (pickup || hasStandaloneTransfer) continue;
      const prefix = value.pickupMinute != null ? "Pickup · " : minute != null ? "Handoff · " : "";
      put(key, { ...wholeDay, title: prefix + overnight, allDay: minute == null,
        minute: minute ?? 0, endMinute: Math.min((minute ?? 0) + 1, 1440) });
    }
    for (const r of events) {
      const p = r.payload,
        base = ordinary(p),
        boundaries = Object.keys(p).filter((k) => k.startsWith("after.")).map(
          (k) => k.slice(6),
        ).sort();
      const anchor = p.originalDate || base.date;
      for (const [idx, start] of [anchor, ...boundaries].entries()) {
        const v = idx === 0 ? base : override(p["after." + start]);
        if (!v) continue;
        const diff = d - epoch(v.date);
        if (diff < 0 || (diff !== 0 && (!v.weekly || diff % 7 !== 0))) continue;
        const nominal = dayKey(epoch(start) + diff);
        if (
          nominal < anchor || (boundaries[idx] && nominal >= boundaries[idx]) ||
          p["one." + nominal]
        ) continue;
        const duration = durationDays(v);
        put("event/" + r.id + nominal, {
          ...v,
          date,
          endDate: duration ? dayKey(d + duration) : undefined,
        });
      }
      for (const [k, v] of Object.entries(p)) {
        if (k.startsWith("one.")) {
          const changed = override(v);
          if (changed?.date === date) {
            put("event/" + r.id + k.slice(4), changed);
          }
        }
      }
    }
  }
  return result;
}
