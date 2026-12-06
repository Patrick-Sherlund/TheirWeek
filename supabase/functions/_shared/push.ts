import { rpc, secret } from "./backend.ts";
import { signingToken } from "./apple.ts";
type Job = { id: number; family_id: string; record_id: string; tokens: { token: string; environment: string }[] };
export async function sendAlerts() {
  const lease = crypto.randomUUID();
  const jobs = await rpc<Job[]>("claim_push_jobs", { p_lease: lease });
  if (!jobs.some((j) => j.tokens.length)) {
    for (const j of jobs) {
      await rpc("finish_push_job", {
        p_id: j.id,
        p_lease: lease,
        p_retry: false,
        p_invalid_tokens: [],
      });
    }
    return;
  }
  const jwt = await signingToken("APNS"), topic = secret("APPLE_BUNDLE_ID");
  for (const job of jobs) {
    let retry = false;
    const invalid: string[] = [];
    for (const target of job.tokens) {
      const host = target.environment === "sandbox"
        ? "api.sandbox.push.apple.com"
        : "api.push.apple.com";
      try {
        const res = await fetch(
          "https://" + host + "/3/device/" + target.token,
          {
            method: "POST",
            signal: AbortSignal.timeout(8000),
            headers: {
              authorization: "bearer " + jwt,
              "apns-topic": topic,
              "apns-push-type": "alert",
              "apns-priority": "10",
              "apns-collapse-id": "custody-" + job.id,
            },
            body: JSON.stringify({
              aps: {
                alert: {
                  title: "TheirWeek",
                  body: "The family calendar has an update.",
                },
                sound: "default",
              },
              family: job.family_id,
              proposal: job.record_id,
            }),
          },
        );
        if (!res.ok) {
          const reason = (await res.json().catch(() => ({}))).reason;
          if (
            res.status === 410 ||
            ["BadDeviceToken", "DeviceTokenNotForTopic"].includes(reason)
          ) invalid.push(target.token);
          else retry = true;
        }
      } catch {
        retry = true;
      }
    }
    await rpc("finish_push_job", {
      p_id: job.id,
      p_lease: lease,
      p_retry: retry,
      p_invalid_tokens: invalid,
    });
  }
}
