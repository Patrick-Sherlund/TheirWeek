import jpeg from "npm:jpeg-js@0.4.4";
import { cleanJPEG } from "../functions/_shared/photo.ts";
const encoded = new Uint8Array(
  jpeg.encode({
    width: 8,
    height: 8,
    data: new Uint8Array(8 * 8 * 4).fill(128),
  }).data,
);
Deno.test("private photo sanitizer drops embedded application metadata and keeps the image decodable", () => {
  const app = new Uint8Array([255, 225, 0, 9, 69, 120, 105, 102, 0, 0, 84]);
  const imported = new Uint8Array(encoded.length + app.length);
  imported.set(encoded.slice(0, 2));
  imported.set(app, 2);
  imported.set(encoded.slice(2), 2 + app.length);
  const out = cleanJPEG(imported, 320);
  if (
    new TextDecoder().decode(out).includes("Exif") ||
    jpeg.decode(out).width !== 8
  ) throw new Error("Photo was not sanitized");
});
Deno.test("private photo sanitizer rejects oversize, incomplete and appended data", () => {
  for (
    const [bytes, edge] of [[encoded, 7], [encoded.slice(0, -5), 320], [
      new Uint8Array([...encoded, 42]),
      320,
    ]] as const
  ) {
    let rejected = false;
    try {
      cleanJPEG(bytes, edge);
    } catch {
      rejected = true;
    }
    if (!rejected) throw new Error("Invalid image accepted");
  }
});
