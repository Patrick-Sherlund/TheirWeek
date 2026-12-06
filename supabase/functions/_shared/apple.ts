import {
  createRemoteJWKSet,
  importPKCS8,
  jwtVerify,
  SignJWT,
} from "npm:jose@6.1.3";
import { secret } from "./backend.ts";
const appleKeys = createRemoteJWKSet(
  new URL("https://appleid.apple.com/auth/keys"),
);
export async function signingToken(prefix: "APPLE" | "APNS") {
  const pem = secret(prefix + "_PRIVATE_KEY").replaceAll("\\n", "\n");
  const key = await importPKCS8(pem, "ES256");
  let jwt = new SignJWT({}).setProtectedHeader({
    alg: "ES256",
    kid: secret(prefix + "_KEY_ID"),
  })
    .setIssuer(secret(prefix + "_TEAM_ID")).setIssuedAt();
  if (prefix === "APPLE") {
    jwt = jwt.setAudience("https://appleid.apple.com").setSubject(
      secret("APPLE_BUNDLE_ID"),
    ).setExpirationTime("5m");
  }
  return await jwt.sign(key);
}
export async function verifyAppleSubject(idToken: string, subject: string) {
  const { payload } = await jwtVerify(idToken, appleKeys, {
    issuer: "https://appleid.apple.com",
    audience: secret("APPLE_BUNDLE_ID"),
  });
  if (!subject || payload.sub !== subject) {
    throw new Error("Apple account mismatch");
  }
}
function unpack(data: string) {
  return Uint8Array.from(atob(data), (v) => v.charCodeAt(0));
}
function pack(data: Uint8Array) {
  return btoa(String.fromCharCode(...data));
}
async function aesKey(name: string) {
  return await crypto.subtle.importKey(
    "raw",
    unpack(secret(name)),
    "AES-GCM",
    false,
    ["encrypt", "decrypt"],
  );
}
export async function seal(
  user: string,
  value: string,
  keyName = "APPLE_TOKEN_ENCRYPTION_KEY",
) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encrypted = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: new TextEncoder().encode(user) },
    await aesKey(keyName),
    new TextEncoder().encode(value),
  );
  return pack(iv) + "." + pack(new Uint8Array(encrypted));
}
export async function unseal(
  user: string,
  value: string,
  keyName = "APPLE_TOKEN_ENCRYPTION_KEY",
) {
  const [iv, data] = value.split(".");
  const decrypted = await crypto.subtle.decrypt(
    {
      name: "AES-GCM",
      iv: unpack(iv),
      additionalData: new TextEncoder().encode(user),
    },
    await aesKey(keyName),
    unpack(data),
  );
  return new TextDecoder().decode(decrypted);
}
export async function appleRequest(
  action: "token" | "revoke",
  values: Record<string, string>,
) {
  const body = new URLSearchParams({
    client_id: secret("APPLE_BUNDLE_ID"),
    client_secret: await signingToken("APPLE"),
    ...values,
  });
  return await fetch("https://appleid.apple.com/auth/" + action, {
    method: "POST",
    body,
  });
}
