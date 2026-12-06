import {
  backend,
  handler,
  HttpFailure,
  identity,
  json,
  mediaVariants,
  rpc,
  uuidPattern,
} from "../_shared/backend.ts";
import { cleanJPEG } from "../_shared/photo.ts";

type Variant = (typeof mediaVariants)[number];
type VariantMap = Record<Variant, Variant>;
const edges: Record<Variant, number> = {
  thumb: 320,
  preview: 1280,
  full: 3072,
};
const identityMap: VariantMap = {
  thumb: "thumb",
  preview: "preview",
  full: "full",
};

function parseVariants(raw: unknown): VariantMap {
  if (raw === undefined) return identityMap;
  if (
    !raw || typeof raw !== "object" || Array.isArray(raw) ||
    Object.keys(raw).length !== 3
  ) {
    throw new HttpFailure(422, "Invalid picture variants");
  }
  const map = raw as VariantMap;
  for (const label of mediaVariants) {
    const physical = map[label];
    if (!mediaVariants.includes(physical) || map[physical] !== physical) {
      throw new HttpFailure(422, "Invalid picture variants");
    }
  }
  return map;
}

export const finalizeMedia = handler(async (request) => {
  const { token, user } = await identity(request);
  const { family_id, asset_id, variants } = await request.json();
  if (
    ![family_id, asset_id].every((x) =>
      typeof x === "string" && uuidPattern.test(x)
    )
  ) {
    throw new HttpFailure(400, "Invalid attachment");
  }
  const plan = parseVariants(variants);
  const state = await rpc<
    { state: string; bytes: number; variants: VariantMap }
  >(
    "prepare_media_finalize",
    { p_family: family_id, p_asset: asset_id, p_variants: plan },
    token,
  );
  if (["ready", "attached"].includes(state.state)) {
    return json({ asset_id, variants: state.variants });
  }

  const prefix = family_id.toLowerCase() + "/" + asset_id.toLowerCase() + "/";
  const files: { key: string; data: Uint8Array<ArrayBuffer> }[] = [];
  let rawBytes = 0, storedBytes = 0;
  for (const physical of mediaVariants) {
    const logical = mediaVariants.filter((label) => plan[label] === physical);
    if (!logical.length) continue;
    const key = prefix + physical + ".jpg";
    const source = await backend(
      "/storage/v1/object/authenticated/media-staging/" + key,
    );
    if (!source.ok) throw new HttpFailure(409, "Picture upload is incomplete");
    const data = new Uint8Array(await source.arrayBuffer());
    rawBytes += data.length;
    if (rawBytes > state.bytes) {
      throw new HttpFailure(422, "Picture exceeds its reservation");
    }
    try {
      const clean = cleanJPEG(
        data,
        Math.min(...logical.map((label) => edges[label])),
      );
      files.push({ key, data: clean });
      storedBytes += clean.length;
    } catch {
      throw new HttpFailure(422, "Unsupported or damaged picture");
    }
  }

  // Validate every object before publishing. Retries use the same fixed plan and immutable source keys.
  for (const file of files) {
    const upload = await backend(
      "/storage/v1/object/family-media/" + file.key,
      undefined,
      {
        method: "POST",
        headers: {
          "Content-Type": "image/jpeg",
          "x-upsert": "true",
          "cache-control": "private, no-store",
        },
        body: file.data,
      },
    );
    if (!upload.ok) throw new HttpFailure(503, "Picture could not be stored");
  }
  await rpc("mark_media_ready", {
    p_family: family_id,
    p_asset: asset_id,
    p_uploader: user.id,
    p_bytes: storedBytes,
    p_variants: plan,
  });
  return json({ asset_id, variants: plan });
});
