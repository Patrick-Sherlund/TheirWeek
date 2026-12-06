import jpeg from "npm:jpeg-js@0.4.4";
import { finalizeMedia } from "../functions/finalize-media/handler.ts";

const a = "10000000-0000-4000-8000-000000000001",
  f = "10000000-0000-4000-8000-000000000002";
const names = ["thumb", "preview", "full"];
const single = { thumb: "full", preview: "full", full: "full" };
const two = { thumb: "thumb", preview: "full", full: "full" };
const identity = { thumb: "thumb", preview: "preview", full: "full" };

function sample(width: number): Uint8Array<ArrayBuffer> {
  return new Uint8Array(
    jpeg.encode({
      width,
      height: 8,
      data: new Uint8Array(width * 8 * 4).fill(105),
    }).data,
  );
}

async function exercise(options: {
  variants?: unknown;
  files: Record<string, Uint8Array<ArrayBuffer>>;
  budget?: number;
  alreadyReady?: boolean;
  failUpload?: boolean;
}) {
  const env = {
    SUPABASE_URL: "http://fixture.invalid",
    SUPABASE_ANON_KEY: "anon",
    SUPABASE_SERVICE_ROLE_KEY: "fixture-admin",
  };
  const prior = Object.keys(env).map((k) => [k, Deno.env.get(k)] as const);
  Object.entries(env).forEach(([k, v]) => Deno.env.set(k, v));
  const original = globalThis.fetch;
  const gets: string[] = [], writes: Record<string, number> = {};
  let marked: Record<string, unknown> | null = null, prepared = 0;
  globalThis.fetch = async (input, init) => {
    const path = new URL(String(input)).pathname;
    if (path === "/auth/v1/user") return Response.json({ id: a });
    if (path.endsWith("/prepare_media_finalize")) {
      prepared++;
      if (
        new Headers(init?.headers).get("Authorization") !== "Bearer test-user"
      ) throw Error("Lost caller context");
      const req = JSON.parse(String(init?.body));
      return Response.json({
        state: options.alreadyReady ? "ready" : "staging",
        bytes: options.budget ?? 6 * 1024 * 1024,
        variants: req.p_variants,
      });
    }
    const file = path.split("/").pop()!.split(".")[0];
    if (path.startsWith("/storage/v1/object/authenticated/media-staging/")) {
      gets.push(file);
      return options.files[file]
        ? new Response(options.files[file])
        : new Response(null, { status: 404 });
    }
    if (
      path.startsWith("/storage/v1/object/family-media/") &&
      init?.method === "POST"
    ) {
      writes[file] = (init.body as Uint8Array).length;
      if (options.failUpload) return new Response(null, { status: 503 });
      return new Response(null, { status: 201 });
    }
    if (path.endsWith("/mark_media_ready")) {
      if (
        new Headers(init?.headers).get("Authorization") !==
          "Bearer fixture-admin"
      ) throw Error("Lost finalizer credentials");
      marked = JSON.parse(String(init?.body));
      return new Response(null, { status: 204 });
    }
    throw Error("Unexpected request");
  };
  try {
    const res = await finalizeMedia(
      new Request("http://fixture.invalid/finalize", {
        method: "POST",
        headers: { Authorization: "Bearer test-user" },
        body: JSON.stringify({
          asset_id: a,
          family_id: f,
          variants: options.variants,
        }),
      }),
    );
    return {
      status: res.status,
      body: await res.json(),
      gets,
      writes,
      marked: marked as Record<string, unknown> | null,
      prepared,
    };
  } finally {
    globalThis.fetch = original;
    prior.forEach(([k, v]) =>
      v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v)
    );
  }
}

Deno.test("finalizer publishes and charges the verified physical objects once for one, two and legacy three-key plans", async () => {
  const small = sample(8), larger = sample(600);
  for (
    const [variants, expected, files] of [
      [single, ["full"], { full: small }],
      [two, ["thumb", "full"], { thumb: small, full: larger }],
      [undefined, names, { thumb: small, preview: larger, full: larger }],
    ] as const
  ) {
    const r = await exercise({ variants, files });
    if (
      r.status !== 200 || r.gets.join() != expected.join() ||
      Object.keys(r.writes).join() != expected.join() ||
      r.marked?.p_bytes !==
        Object.values(r.writes).reduce((sum, x) => sum + x, 0) ||
      JSON.stringify(r.marked.p_variants) !==
        JSON.stringify(variants ?? identity) ||
      JSON.stringify(r.body.variants) !== JSON.stringify(variants ?? identity)
    ) throw Error("Wrong physical publication or billing");
  }
  const retry = await exercise({
    variants: single,
    files: {},
    alreadyReady: true,
  });
  if (
    retry.status !== 200 || retry.gets.length ||
    Object.keys(retry.writes).length || retry.marked
  ) throw Error("Ready retry republished an asset");
});

Deno.test("finalizer rejects invalid aliases, oversized shared thumbnails, missing objects and raw budget violations before publication", async () => {
  for (
    const plan of [
      {},
      { ...single, full: "thumb" },
      { ...single, full: "../elsewhere" },
      { ...single, extra: "full" },
      null,
    ]
  ) {
    const r = await exercise({ variants: plan, files: {} });
    if (r.status !== 422 || r.prepared !== 0 || r.marked) {
      throw Error("Malformed plan accepted");
    }
  }
  const small = sample(8), wide = sample(321);
  for (
    const [opts, status] of [
      [{ variants: single, files: { full: wide } }, 422],
      [{ variants: two, files: { thumb: small } }, 409],
      [
        { variants: single, files: { full: small }, budget: small.length - 1 },
        422,
      ],
    ] as const
  ) {
    const r = await exercise(opts);
    if (r.status !== status || Object.keys(r.writes).length || r.marked) {
      throw Error("Unverified partial publication");
    }
  }
  const failed = await exercise({
    variants: single,
    files: { full: small },
    failUpload: true,
  });
  if (failed.status !== 503 || failed.marked) {
    throw Error("Marked ready after Storage failure");
  }
});
