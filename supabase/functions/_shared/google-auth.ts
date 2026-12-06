import { secret } from "./backend.ts";
export const calendarScope =
  "https://www.googleapis.com/auth/calendar.app.created";
export const googleKey = "GOOGLE_TOKEN_ENCRYPTION_KEY";
export const hex = (b: Uint8Array) =>
  Array.from(b, (v) => v.toString(16).padStart(2, "0")).join("");
export async function sha256(text: string) {
  return hex(
    new Uint8Array(
      await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)),
    ),
  );
}
export async function googleToken(values: Record<string, string>) {
  const body = new URLSearchParams({
    client_id: secret("GOOGLE_CLIENT_ID"),
    client_secret: secret("GOOGLE_CLIENT_SECRET"),
    ...values,
  });
  return await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    body,
    signal: AbortSignal.timeout(10000),
  });
}
