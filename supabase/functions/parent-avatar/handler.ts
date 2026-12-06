import {
  backend,
  handler,
  HttpFailure,
  identity,
  json,
  uuidPattern,
} from "../_shared/backend.ts";
import { cleanJPEG } from "../_shared/photo.ts";

const byteLimit = 96 * 1024;
const encodedLimit = 4 * Math.ceil(byteLimit / 3);

async function readPayload(request: Request) {
  const reader = request.body?.getReader();
  if (!reader) throw new HttpFailure(400, "Choose a photo to save.");
  const decoder = new TextDecoder();
  let size = 0;
  let text = "";
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    size += value.length;
    if (size > encodedLimit + 1024) {
      await reader.cancel();
      throw new HttpFailure(413, "Choose a smaller photo.");
    }
    text += decoder.decode(value, { stream: true });
  }
  let body;
  try {
    body = JSON.parse(text + decoder.decode());
  } catch {
    throw new HttpFailure(400, "The photo edit could not be read.");
  }
  if (
    !body || typeof body !== "object" ||
    typeof body.family_id !== "string" || !uuidPattern.test(body.family_id) ||
    typeof body.operation_id !== "string" ||
    !uuidPattern.test(body.operation_id) ||
    (body.expected_revision !== null &&
      (typeof body.expected_revision !== "string" ||
        !uuidPattern.test(body.expected_revision))) ||
    (body.jpeg_base64 !== null && typeof body.jpeg_base64 !== "string")
  ) {
    throw new HttpFailure(400, "The photo edit could not be read.");
  }
  let jpeg: Uint8Array<ArrayBuffer> | null = null;
  if (body.jpeg_base64 !== null) {
    if (body.jpeg_base64.length > encodedLimit) {
      throw new HttpFailure(413, "Choose a smaller photo.");
    }
    try {
      const raw = Uint8Array.from(
        atob(body.jpeg_base64),
        (char) => char.charCodeAt(0),
      );
      jpeg = cleanJPEG(raw, 256, true);
    } catch {
      throw new HttpFailure(422, "Choose a readable profile photo.");
    }
  }
  return {
    family: body.family_id,
    operation: body.operation_id,
    expected: body.expected_revision,
    jpeg,
  };
}

async function hash(bytes: Uint8Array<ArrayBuffer>) {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join(
    "",
  );
}

type AvatarState = {
  avatar_revision: string;
  has_avatar: boolean;
  committed?: boolean;
};

async function command(
  name: string,
  body: Record<string, unknown>,
): Promise<AvatarState> {
  const response = await backend("/rest/v1/rpc/" + name, undefined, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  if (response.ok) return await response.json();
  if (response.status === 403 || response.status === 401) {
    throw new HttpFailure(403, "Active parent membership required.");
  }
  const error = await response.json().catch(() => ({}));
  if (error.code === "P0001") {
    if (error.message === "Media storage budget reached") {
      throw new HttpFailure(507, "Family photo storage is full.");
    }
    if (error.message === "Too many unfinished photo edits") {
      throw new HttpFailure(
        429,
        "Finish the pending photo edit or retry later.",
      );
    }
    throw new HttpFailure(409, "The photo changed. Refresh and try again.");
  }
  throw new HttpFailure(503, "Couldn't save the photo. Try again.");
}

export const updateParentAvatar = handler(async (request) => {
  const { user } = await identity(request);
  const edit = await readPayload(request);
  const scope = {
    p_user: user.id,
    p_family: edit.family,
    p_operation: edit.operation,
  };
  const digest = edit.jpeg ? await hash(edit.jpeg) : null;
  const state = await command("prepare_parent_avatar", {
    ...scope,
    p_expected: edit.expected,
    p_bytes: edit.jpeg?.length ?? 0,
    p_digest: digest,
  });
  if (state.committed) {
    return json({
      avatar_revision: state.avatar_revision,
      has_avatar: state.has_avatar,
    });
  }
  if (edit.jpeg) {
    const path = "parent-avatars/" + user.id + "/" + state.avatar_revision +
      ".jpg";
    const put = await backend("/storage/v1/object/" + path, undefined, {
      method: "POST",
      headers: {
        "Content-Type": "image/jpeg",
        "x-upsert": "false",
        "Cache-Control": "no-store",
      },
      body: edit.jpeg,
    });
    if (!put.ok) {
      if (put.status !== 400 && put.status !== 409) {
        throw new HttpFailure(503, "Couldn't upload the photo. Try again.");
      }
      // A lost response or simultaneous retry can find its immutable upload already there.
      const existing = await backend(
        "/storage/v1/object/authenticated/" + path,
      );
      if (
        !existing.ok ||
        await hash(new Uint8Array(await existing.arrayBuffer())) !== digest
      ) {
        throw new HttpFailure(503, "Couldn't verify the photo. Try again.");
      }
    }
  }
  return json(await command("publish_parent_avatar", scope));
});
