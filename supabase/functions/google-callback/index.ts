import { createRemoteJWKSet, jwtVerify } from "npm:jose@6.1.3";
import { rpc, secret } from "../_shared/backend.ts";
import { seal } from "../_shared/apple.ts";
import {
  calendarScope,
  googleKey,
  googleToken,
  sha256,
} from "../_shared/google-auth.ts";
const keys = createRemoteJWKSet(
  new URL("https://www.googleapis.com/oauth2/v3/certs"),
);
const redirect = (status: string) =>
  new Response(null, {
    status: 302,
    headers: {
      location: "theirweek://google-complete?status=" + status,
      "Cache-Control": "no-store",
      "Referrer-Policy": "no-referrer",
    },
  });
Deno.serve(async (req) => {
  if (req.method !== "GET") return new Response(null, { status: 405 });
  const params = new URL(req.url).searchParams;
  const state = params.get("state");
  if (!state || !/^[0-9a-f]{64}$/.test(state)) return redirect("failed");
  let consumed: { id: string; generation: number } | undefined;
  try {
    const link = await rpc<
      { id: string; google_subject: string | null; generation: number }
    >("google_consume_state", { p_hash: await sha256(state) });
    consumed = link;
    const abort = async (status: string) => {
      await rpc("google_cancel_authorization", {
        p_id: link.id,
        p_generation: link.generation,
      });
      return redirect(status);
    };
    const code = params.get("code");
    if (!code) return await abort("cancelled");
    const res = await googleToken({
      grant_type: "authorization_code",
      code,
      redirect_uri: secret("GOOGLE_REDIRECT_URI"),
    });
    if (!res.ok) return await abort("failed");
    const data = await res.json();
    if (
      typeof data.refresh_token !== "string" ||
      !data.scope?.split(" ").includes(calendarScope)
    ) return await abort("failed");
    const { payload } = await jwtVerify(data.id_token, keys, {
      issuer: ["accounts.google.com", "https://accounts.google.com"],
      audience: secret("GOOGLE_CLIENT_ID"),
    });
    if (
      !payload.sub ||
      (link.google_subject && link.google_subject !== payload.sub)
    ) return await abort("wrong_account");
    await rpc("google_authorized", {
      p_id: link.id,
      p_generation: link.generation,
      p_token: await seal(link.id, data.refresh_token, googleKey),
      p_subject: payload.sub,
    });
    return redirect("connected");
  } catch {
    if (consumed) {
      await rpc("google_cancel_authorization", {
        p_id: consumed.id,
        p_generation: consumed.generation,
      }).catch(() => {});
    }
    return redirect("failed");
  }
});
