import {
  backend,
  handler,
  HttpFailure,
  identity,
  json,
  rpc,
} from "../_shared/backend.ts";
Deno.serve(handler(async (request) => {
  const { user, token } = await identity(request);
  const authAge = Date.now() - Date.parse(user.last_sign_in_at);
  if (
    !Number.isFinite(authAge) || authAge < 0 || authAge > 600000 ||
    !await rpc<boolean>("recent_deletion_session", {}, token)
  ) throw new HttpFailure(401, "Sign in again to delete the account");
  await rpc("begin_account_deletion", { p_user: user.id });
  const removal = await backend("/auth/v1/admin/users/" + user.id, undefined, {
    method: "DELETE",
  });
  if (removal.ok || removal.status === 404) {
    await rpc("finish_deletion_step", { p_user: user.id, p_step: "auth" });
  }
  // Auth and Apple provider failures are retried independently by the credentialed worker.
  return json({ status: "accepted" }, 202);
}));
