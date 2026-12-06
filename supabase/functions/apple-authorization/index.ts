import {
  handler,
  HttpFailure,
  identity,
  json,
  rpc,
} from "../_shared/backend.ts";
import { appleRequest, seal, verifyAppleSubject } from "../_shared/apple.ts";
Deno.serve(handler(async (request) => {
  const { user } = await identity(request);
  const { code } = await request.json();
  if (typeof code !== "string" || !code || code.length > 8192) {
    throw new HttpFailure(400, "Apple authorization code required");
  }
  const subject = user.identities?.find((i) => i.provider === "apple")
    ?.identity_data?.sub;
  if (!subject) throw new HttpFailure(403, "An Apple account is required");
  const response = await appleRequest("token", {
    grant_type: "authorization_code",
    code,
  });
  if (!response.ok) {
    throw new HttpFailure(409, "Please authorize with Apple again");
  }
  const result = await response.json();
  await verifyAppleSubject(result.id_token, subject);
  if (typeof result.refresh_token !== "string" || !result.refresh_token) {
    throw new HttpFailure(409, "Please authorize with Apple again");
  }
  await rpc("save_apple_credential", {
    p_user: user.id,
    p_ciphertext: await seal(user.id, result.refresh_token),
  });
  return json({ saved: true });
}));
