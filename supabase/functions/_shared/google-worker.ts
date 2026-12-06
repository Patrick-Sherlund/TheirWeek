import { Temporal } from "npm:@js-temporal/polyfill@0.5.1";
import { rpc } from "./backend.ts";
import { unseal } from "./apple.ts";
import { type CalendarBody, expandCalendar, type Mapping } from "./calendar.ts";
import { googleKey, googleToken, hex, sha256 } from "./google-auth.ts";

type Job = {
  id: string;
  generation: number;
  state: string;
  token: string | null;
  calendar_id: string | null;
  zone: string | null;
  create_started: boolean;
  remove_events: boolean;
  members: Record<string, string>;
  records: { id: string; kind: string; payload: Record<string, string> }[];
  maps: Mapping[];
};
export async function googleEventId(namespace: string, name: string) {
  const ns = Uint8Array.from(
    namespace.replaceAll("-", "").match(/../g)!,
    (h) => parseInt(h, 16),
  );
  const bytes = new TextEncoder().encode(name),
    source = new Uint8Array(16 + bytes.length);
  source.set(ns);
  source.set(bytes, 16);
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-1", source))
    .slice(0, 16);
  digest[6] = (digest[6] & 15) | 80;
  digest[8] = (digest[8] & 63) | 128;
  return hex(digest);
}

export async function syncGoogle() {
  const lease = crypto.randomUUID();
  const job = await rpc<Job | null>("google_claim", { p_lease: lease });
  if (!job) return;
  const step = async (action: string, p_data: Record<string, unknown> = {}) => {
    const ok = await rpc<boolean>("google_progress", {
      p_id: job.id,
      p_lease: lease,
      p_generation: job.generation,
      p_action: action,
      p_data,
    });
    if (!ok) throw new Error("Calendar job superseded");
  };
  try {
    if (!job.token) {
      await step("disconnected");
      return;
    }
    const refresh = await unseal(job.id, job.token, googleKey);
    const disconnect = async () => {
      await step("fence");
      const rev = await fetch("https://oauth2.googleapis.com/revoke", {
        method: "POST",
        body: new URLSearchParams({ token: refresh }),
        signal: AbortSignal.timeout(8000),
      });
      if (
        !rev.ok &&
        (rev.status !== 400 ||
          (await rev.json().catch(() => ({}))).error !== "invalid_token")
      ) throw new Error("Revoke later");
      await step("disconnected");
    };
    if (
      job.state === "disconnecting" &&
      (!job.remove_events || !job.calendar_id || !job.maps.length)
    ) {
      await disconnect();
      return;
    }
    const grant = await googleToken({
      grant_type: "refresh_token",
      refresh_token: refresh,
    });
    const creds = await grant.json();
    if (!grant.ok) {
      if (creds.error === "invalid_grant") {
        await step(
          job.state === "disconnecting" ? "disconnected" : "reconnect",
        );
        return;
      }
      throw new Error("Refresh later");
    }
    async function google(
      path: string,
      method = "GET",
      value?: unknown,
      etag?: string,
    ) {
      await step("fence");
      const headers = new Headers({
        authorization: "Bearer " + creds.access_token,
      });
      if (value !== undefined) headers.set("Content-Type", "application/json");
      if (etag) headers.set("If-Match", etag);
      return await fetch("https://www.googleapis.com/calendar/v3/" + path, {
        method,
        headers,
        body: value === undefined ? undefined : JSON.stringify(value),
        signal: AbortSignal.timeout(6000),
      });
    }
    let calendar = job.calendar_id;
    if (!calendar) {
      if (job.create_started) {
        await step("recovery");
        return;
      }
      await step("create");
      const result = await google("calendars", "POST", {
        summary: "TheirWeek",
        timeZone: job.zone,
        description: "TheirWeek connection " + job.id,
      });
      if (!result.ok) {
        await step("recovery");
        return;
      }
      const data = await result.json();
      calendar = data.id;
      if (!calendar) throw new Error("Calendar creation uncertain");
      await step("calendar", { calendar_id: calendar });
    }
    const path = "calendars/" + encodeURIComponent(calendar) + "/events";
    const need = job.state === "disconnecting"
      ? new Map<string, { day: string; body: CalendarBody }>()
      : expandCalendar(
        job.records,
        job.members,
        job.zone!,
        Temporal.Now.plainDateISO(job.zone!).toString(),
        job.maps,
      );
    const mapped = new Map(job.maps.map((m) => [m.key, m]));
    let progress = 0;
    const deadline = Date.now() + 48000;
    const remaining = () => progress >= 12 || Date.now() > deadline;
    // Reconcile only events carrying this connection's opaque marker. Never delete the calendar itself.
    for (const m of job.maps) {
      if (need.has(m.key)) continue;
      if (remaining()) {
        await step("more");
        return;
      }
      const remote = await google(path + "/" + m.event_id);
      progress++;
      if (remote.status !== 404 && remote.status !== 410) {
        if (!remote.ok) throw new Error("Calendar lookup failed");
        const row = await remote.json();
        if (row.status !== "cancelled") {
          const marker = await sha256(job.id + "|" + m.key);
          if (row.extendedProperties?.private?.theirweek !== marker) {
            await step("recovery");
            return;
          }
          const deleted = await google(
            path + "/" + m.event_id,
            "DELETE",
            undefined,
            row.etag,
          );
          if (!deleted.ok && deleted.status !== 404 && deleted.status !== 410) {
            throw new Error("Retry removal");
          }
        }
      }
      await step("forget", { key: m.key });
    }
    if (job.state === "disconnecting") {
      await disconnect();
      return;
    }
    for (const [key, wanted] of need) {
      const m = mapped.get(key),
        fingerprint = await sha256(JSON.stringify(wanted.body));
      if (
        m?.fingerprint === fingerprint && m.checked_at &&
        Date.now() - Date.parse(m.checked_at) < 7 * 86400000
      ) continue;
      if (remaining()) {
        await step("more");
        return;
      }
      const event_id = m?.event_id ?? await googleEventId(job.id, key);
      const marker = await sha256(job.id + "|" + key);
      const desired = {
        ...wanted.body,
        extendedProperties: { private: { theirweek: marker } },
      };
      if (!m) {
        await step("mapping", {
          key,
          event_id,
          day: wanted.day,
          fingerprint: null,
        });
      }
      const current = await google(path + "/" + event_id);
      progress++;
      if (current.ok) {
        const row = await current.json();
        if (
          row.status === "cancelled" ||
          row.extendedProperties?.private?.theirweek !== marker
        ) {
          await step("recovery");
          return;
        }
        // Check the actual provider result even when the local fingerprint was unchanged.
        const sameBound = (
          a: { date?: string; dateTime?: string },
          b: { date?: string; dateTime?: string },
        ) =>
          a.date === b.date &&
          (a.dateTime || b.dateTime
            ? Date.parse(a.dateTime || "") === Date.parse(b.dateTime || "")
            : true);
        if (
          row.summary !== desired.summary ||
          !sameBound(row.start, desired.start) ||
          !sameBound(row.end, desired.end)
        ) {
          const edit = await google(
            path + "/" + event_id,
            "PATCH",
            desired,
            row.etag,
          );
          if (!edit.ok) throw new Error("Refetch changed event");
        }
      } else if (current.status === 404) {
        const created = await google(path, "POST", {
          id: event_id,
          ...desired,
        });
        if (!created.ok) throw new Error("Refetch uncertain insert");
      } else if (current.status === 410) {
        await step("recovery");
        return;
      } else throw new Error("Provider lookup failed");
      await step("mapping", { key, event_id, day: wanted.day, fingerprint });
    }
    await step("done");
  } catch {
    // A stale worker cannot change the connection state or checkpoint a newer generation.
    await step("retry").catch(() => {});
  }
}
