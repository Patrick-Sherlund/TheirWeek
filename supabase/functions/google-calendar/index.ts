import {
  handler,
  HttpFailure,
  identity,
  json,
  rpc,
  secret,
  uuidPattern,
} from "../_shared/backend.ts";
import {
  calendarScope,
  googleKey,
  googleToken,
  hex,
  sha256,
} from "../_shared/google-auth.ts";
import { unseal } from "../_shared/apple.ts";
Deno.serve(handler(async (req) => {
  const { token, user } = await identity(req);
  const { action, family_id, remove_events, calendar_id } = await req.json();
  if (typeof family_id !== "string" || !uuidPattern.test(family_id)) {
    throw new HttpFailure(400, "Invalid family");
  }
  if (action === "start" || action === "connect") {
    const state = hex(crypto.getRandomValues(new Uint8Array(32)));
    const url = new URL("https://accounts.google.com/o/oauth2/v2/auth");
    url.search = new URLSearchParams({
      client_id: secret("GOOGLE_CLIENT_ID"),
      redirect_uri: secret("GOOGLE_REDIRECT_URI"),
      response_type: "code",
      scope: "openid " + calendarScope,
      access_type: "offline",
      prompt: "consent",
      state,
    }).toString();
    await rpc("google_start", {
      p_family_id: family_id,
      p_state_hash: await sha256(state),
    }, token);
    return json({ url: url.toString() });
  }
  if (action === "recover") {
    if (typeof calendar_id !== "string" || calendar_id.length > 512) {
      throw new HttpFailure(
        400,
        "Supply the Calendar ID from Google Calendar settings",
      );
    }
    const link = await rpc<
      { id: string; token: string; generation: number } | null
    >("google_recovery_info", { p_user: user.id, p_family: family_id });
    if (!link) {
      throw new HttpFailure(409, "Connection cannot adopt this calendar");
    }
    const grant = await googleToken({
      grant_type: "refresh_token",
      refresh_token: await unseal(link.id, link.token, googleKey),
    });
    if (!grant.ok) {
      throw new HttpFailure(409, "Google authorization is unavailable");
    }
    const bearer = (await grant.json()).access_token;
    const found = await fetch(
      "https://www.googleapis.com/calendar/v3/calendars/" +
        encodeURIComponent(calendar_id),
      { headers: { authorization: "Bearer " + bearer } },
    );
    if (
      !found.ok ||
      (await found.json()).description !== "TheirWeek connection " + link.id
    ) {
      throw new HttpFailure(
        409,
        "This calendar does not belong to this connection",
      );
    }
    await rpc("google_recovered", {
      p_id: link.id,
      p_generation: link.generation,
      p_calendar_id: calendar_id,
    });
    return json({ status: "connected" });
  }
  if (action !== "sync" && action !== "disconnect") {
    throw new HttpFailure(400, "Unknown action");
  }
  await rpc("google_change", {
    p_family_id: family_id,
    p_action: action,
    p_remove: remove_events === true,
  }, token);
  return json({ status: action === "sync" ? "queued" : "disconnecting" });
}));
