import jpeg from "npm:jpeg-js@0.4.4";
import { updateParentAvatar } from "../functions/parent-avatar/handler.ts";

const owner = crypto.randomUUID();
const family = crypto.randomUUID();
const revision = crypto.randomUUID();

function source(width: number, height: number) {
  const bytes = jpeg.encode({
    width,
    height,
    data: new Uint8Array(width * height * 4).fill(145),
  }).data;
  return btoa(Array.from(bytes, (n) => String.fromCharCode(n)).join(""));
}

async function send(edit: Record<string, unknown>, route: typeof fetch) {
  const prior = globalThis.fetch;
  const env = {
    SUPABASE_URL: "http://fixture.invalid",
    SUPABASE_ANON_KEY: "anon",
    SUPABASE_SERVICE_ROLE_KEY: "fixture-service",
  };
  const previousEnv = Object.keys(env).map((key) =>
    [key, Deno.env.get(key)] as const
  );
  try {
    globalThis.fetch = route;
    for (const [key, value] of Object.entries(env)) Deno.env.set(key, value);
    return await updateParentAvatar(
      new Request("http://fixture.invalid/parent-avatar", {
        method: "POST",
        headers: { Authorization: "Bearer fixture-parent" },
        body: JSON.stringify({
          operation_id: crypto.randomUUID(),
          family_id: family,
          expected_revision: null,
          ...edit,
        }),
      }),
    );
  } finally {
    globalThis.fetch = prior;
    for (const [key, value] of previousEnv) {
      value === undefined ? Deno.env.delete(key) : Deno.env.set(key, value);
    }
  }
}

Deno.test("avatar upload requires authentication and an actual small square JPEG before reservation", async () => {
  let unexpected = 0;
  const authOnly: typeof fetch = async (input) => {
    if (String(input).endsWith("/auth/v1/user")) {
      return Response.json({ id: owner });
    }
    unexpected++;
    throw Error("Unexpected command");
  };
  for (const jpeg_base64 of ["bad-image", source(8, 9), source(257, 257)]) {
    if ((await send({ jpeg_base64 }, authOnly)).status !== 422) {
      throw Error("Unusable photo accepted");
    }
  }
  if (
    (await send({ jpeg_base64: "a".repeat(132000) }, authOnly)).status !==
      413 || unexpected
  ) {
    throw Error("Large request reached database or storage");
  }
  const denied = await send(
    { jpeg_base64: null },
    async () => new Response(null, { status: 401 }),
  );
  if (denied.status !== 401) throw Error("Anonymous edit allowed");
});

Deno.test("a failed replacement preserves the current revision and an identical uploaded retry commits once", async () => {
  const image = source(12, 12);
  const edit = {
    operation_id: crypto.randomUUID(),
    expected_revision: crypto.randomUUID(),
    jpeg_base64: image,
    user_id: crypto.randomUUID(),
  };
  let fail = true,
    uploaded: Uint8Array<ArrayBuffer> | undefined,
    committed = false,
    publishes = 0;
  const endpoint: typeof fetch = async (input, init) => {
    const path = new URL(String(input)).pathname;
    if (path === "/auth/v1/user") return Response.json({ id: owner });
    if (
      path.endsWith("/prepare_parent_avatar") ||
      path.endsWith("/publish_parent_avatar")
    ) {
      const args = JSON.parse(String(init?.body));
      if (
        args.p_user !== owner || args.p_operation !== edit.operation_id ||
        args.p_family !== family
      ) throw Error("Used unverified identity or changed scope");
      if (path.endsWith("/prepare_parent_avatar")) {
        return Response.json({
          avatar_revision: revision,
          has_avatar: true,
          committed,
        });
      }
      publishes++;
      committed = true;
      return Response.json({ avatar_revision: revision, has_avatar: true });
    }
    if (
      path ===
        "/storage/v1/object/parent-avatars/" + owner + "/" + revision + ".jpg"
    ) {
      if (new Headers(init?.headers).get("x-upsert") !== "false") {
        throw Error("Mutable object upload");
      }
      if (uploaded) return new Response(null, { status: 409 });
      // S3 persisted the body, then the first caller lost its response.
      uploaded = init?.body as Uint8Array<ArrayBuffer>;
      return new Response(null, { status: fail ? 503 : 201 });
    }
    if (path.includes("/authenticated/parent-avatars/")) {
      return new Response(uploaded);
    }
    throw Error("Unexpected operation");
  };
  if ((await send(edit, endpoint)).status !== 503 || committed) {
    throw Error("Published after failed upload");
  }
  fail = false;
  if (
    (await send(edit, endpoint)).status !== 200 ||
    (await send(edit, endpoint)).status !== 200 || publishes !== 1
  ) {
    throw Error("Upload retry was not idempotent");
  }
});
