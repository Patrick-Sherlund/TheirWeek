import { sendAlerts } from "../_shared/push.ts";
import { syncGoogle } from "../_shared/google-worker.ts";
import {
  backend,
  handler,
  HttpFailure,
  json,
  mediaVariants,
  rpc,
  secret,
} from "../_shared/backend.ts";
import { appleRequest, unseal } from "../_shared/apple.ts";

async function clearMedia() {
  const jobs = await rpc<{ id: string; family_id: string; state: string }[]>(
    "media_cleanup_jobs",
    {},
  );
  for (const j of jobs) {
    const prefixes = mediaVariants.map((v) =>
      j.family_id + "/" + j.id + "/" + v + ".jpg"
    );
    const buckets = j.state === "deleting"
      ? ["media-staging", "family-media"]
      : ["media-staging"];
    for (const bucket of buckets) {
      const result = await backend("/storage/v1/object/" + bucket, undefined, {
        method: "DELETE",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ prefixes }),
      });
      if (!result.ok) throw new Error("Object removal failed");
    }
    await rpc("finish_media_cleanup", { p_asset: j.id, p_state: j.state });
  }
}
async function clearAvatars() {
  const jobs = await rpc<
    { user_id: string; revision: string; bytes: number }[]
  >("avatar_cleanup_jobs", {});
  for (const job of jobs) {
    if (job.bytes > 0) {
      const result = await backend(
        "/storage/v1/object/parent-avatars",
        undefined,
        {
          method: "DELETE",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            prefixes: [job.user_id + "/" + job.revision + ".jpg"],
          }),
        },
      );
      if (!result.ok) throw new Error("Avatar removal failed");
    }
    await rpc("finish_avatar_cleanup", { p_revision: job.revision });
  }
}

async function clearAccounts() {
  const jobs = await rpc<
    {
      user_id: string;
      ciphertext: string | null;
      apple_done: boolean;
      auth_done: boolean;
    }[]
  >("pending_deletions", {});
  for (const job of jobs) {
    if (!job.auth_done) {
      const res = await backend(
        "/auth/v1/admin/users/" + job.user_id,
        undefined,
        { method: "DELETE" },
      );
      if (res.ok || res.status === 404) {
        await rpc("finish_deletion_step", {
          p_user: job.user_id,
          p_step: "auth",
        });
      }
    }
    if (!job.apple_done && job.ciphertext) {
      const token = await unseal(job.user_id, job.ciphertext);
      const result = await appleRequest("revoke", {
        token,
        token_type_hint: "refresh_token",
      });
      if (result.ok) {
        await rpc("finish_deletion_step", {
          p_user: job.user_id,
          p_step: "apple",
        });
      }
    }
  }
}
Deno.serve(handler(async (request) => {
  const supplied = request.headers.get("authorization") || "";
  if (supplied !== "Bearer " + secret("DISPATCH_SECRET")) {
    throw new HttpFailure(401, "Worker authorization required");
  }
  const results = await Promise.allSettled([
    clearAccounts(),
    clearMedia(),
    clearAvatars(),
    sendAlerts(),
    syncGoogle(),
  ]);
  if (results.some((r) => r.status === "rejected")) {
    throw new HttpFailure(503, "Some jobs require another attempt");
  }
  return json({ completed: true });
}));
