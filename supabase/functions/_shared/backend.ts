// Public handlers explicitly validate the JWT with Supabase Auth before using elevated credentials.
export function secret(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error("Missing service configuration");
  return value;
}
export class HttpFailure extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}
export const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function json(data: unknown, status = 200) {
  return Response.json(data, {
    status,
    headers: { "Cache-Control": "no-store" },
  });
}
export function handler(action: (request: Request) => Promise<Response>) {
  return async (request: Request) => {
    if (request.method !== "POST") return json({ error: "POST required" }, 405);
    try {
      return await action(request);
    } catch (e) {
      if (e instanceof HttpFailure) return json({ error: e.message }, e.status);
      return json({ error: "Service temporarily unavailable" }, 503);
    }
  };
}
export async function backend(
  path: string,
  token?: string,
  init: RequestInit = {},
) {
  const key = secret(token ? "SUPABASE_ANON_KEY" : "SUPABASE_SERVICE_ROLE_KEY");
  const headers = new Headers(init.headers);
  headers.set("apikey", key);
  headers.set("Authorization", token || "Bearer " + key);
  return await fetch(secret("SUPABASE_URL") + path, { ...init, headers });
}
export async function rpc<T>(
  name: string,
  body: Record<string, unknown>,
  token?: string,
): Promise<T> {
  const response = await backend("/rest/v1/rpc/" + name, token, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  if (!response.ok) {
    throw new HttpFailure(
      response.status === 403 ? 403 : 409,
      "The requested operation could not be completed",
    );
  }
  const text = await response.text();
  return text ? JSON.parse(text) : JSON.parse("null");
}
export interface VerifiedUser {
  id: string;
  last_sign_in_at: string;
  identities?: { provider: string; identity_data?: { sub?: string } }[];
}
export async function identity(
  request: Request,
): Promise<{ user: VerifiedUser; token: string }> {
  const token = request.headers.get("Authorization") || "";
  if (!token.startsWith("Bearer ")) {
    throw new HttpFailure(401, "Please sign in");
  }
  const response = await backend("/auth/v1/user", token);
  if (!response.ok) throw new HttpFailure(401, "Please sign in again");
  return { user: await response.json(), token };
}
export const mediaVariants = ["thumb", "preview", "full"] as const;
