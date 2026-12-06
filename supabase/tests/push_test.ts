import { sendAlerts } from "../functions/_shared/push.ts";
import { exportPKCS8, generateKeyPair, jwtVerify } from "npm:jose@6.1.3";
Deno.test("APNs dispatch signs a provider token, sends generic alerts, and retries temporary failures", async () => {
  const { publicKey, privateKey } = await generateKeyPair("ES256", {
    extractable: true,
  });
  const vars: Record<string, string> = {
    APNS_PRIVATE_KEY: await exportPKCS8(privateKey),
    APNS_KEY_ID: "testkey",
    APNS_TEAM_ID: "testteam",
    APPLE_BUNDLE_ID: "example.fixture",
    SUPABASE_URL: "http://fixture.invalid",
    SUPABASE_SERVICE_ROLE_KEY: "test-only",
  };
  const previous = Object.fromEntries(
    Object.keys(vars).map((k) => [k, Deno.env.get(k)]),
  );
  for (const [k, v] of Object.entries(vars)) Deno.env.set(k, v);
  const original = globalThis.fetch, hosts: string[] = [];
  let completed = false;
  globalThis.fetch = async (input, init) => {
    const url = new URL(String(input));
    if (url.pathname.endsWith("/claim_push_jobs")) {
      return Response.json([{
        id: 42,
        family_id: "20000000-0000-4000-8000-000000000001",
        record_id: "20000000-0000-4000-8000-000000000002",
        tokens: [{ token: "ab01", environment: "sandbox" }, {
          token: "ab02",
          environment: "production",
        }],
      }]);
    }
    if (url.pathname.endsWith("/finish_push_job")) {
      const args = JSON.parse(String(init?.body));
      if (
        args.p_retry !== true || args.p_invalid_tokens.length !== 1 ||
        args.p_invalid_tokens[0] !== "ab01"
      ) throw new Error("Wrong retry state");
      completed = true;
      return new Response(null);
    }
    hosts.push(url.host);
    const headers = new Headers(init?.headers),
      jwt = headers.get("authorization")!.slice(7);
    const { payload, protectedHeader } = await jwtVerify(jwt, publicKey, {
      issuer: "testteam",
      algorithms: ["ES256"],
    });
    if (
      !payload.iat || protectedHeader.kid !== "testkey" ||
      headers.get("apns-topic") !== "example.fixture"
    ) throw new Error("Invalid token or topic");
    const alert = JSON.parse(String(init?.body));
    if (
      Object.keys(alert).sort().join() !== "aps,family,proposal" ||
      alert.family !== "20000000-0000-4000-8000-000000000001" ||
      alert.proposal !== "20000000-0000-4000-8000-000000000002" ||
      alert.aps.alert.body !== "The family calendar has an update."
    ) throw new Error("Unexpected notification payload");
    return Response.json({
      reason: url.pathname.endsWith("ab01")
        ? "Unregistered"
        : "TooManyRequests",
    }, { status: url.pathname.endsWith("ab01") ? 410 : 429 });
  };
  try {
    await sendAlerts();
    if (
      !completed ||
      hosts.join() !== "api.sandbox.push.apple.com,api.push.apple.com"
    ) throw new Error("APNs routing mismatch");
  } finally {
    globalThis.fetch = original;
    for (const [k, v] of Object.entries(previous)) {
      if (v === undefined) Deno.env.delete(k);
      else Deno.env.set(k, v);
    }
  }
});
