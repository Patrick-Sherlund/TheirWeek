import jpeg from "npm:jpeg-js@0.4.4";

export function cleanJPEG(
  bytes: Uint8Array,
  edge: number,
  square = false,
): Uint8Array<ArrayBuffer> {
  if (bytes.length < 4 || bytes[0] !== 255 || bytes[1] !== 216) {
    throw new Error("Invalid JPEG");
  }
  const parts: Uint8Array[] = [bytes.subarray(0, 2)];
  let segments = 0;
  let at = 2, frame = false, scan = false, finished = false;
  while (at < bytes.length) {
    if (++segments > 4096) throw new Error("Excessive JPEG segments");
    const start = at;
    if (bytes[at++] !== 255) throw new Error("Missing marker");
    while (bytes[at] === 255) at++;
    const marker = bytes[at++];
    if (marker === 0xd9) {
      parts.push(bytes.subarray(start, at));
      finished = true;
      break;
    }
    if (at + 2 > bytes.length) throw new Error("Truncated JPEG");
    const length = bytes[at] * 256 + bytes[at + 1], next = at + length;
    if (length < 2 || next > bytes.length) throw new Error("Invalid segment");
    if ([0xc0, 0xc1, 0xc2].includes(marker)) {
      const h = bytes[at + 3] * 256 + bytes[at + 4],
        w = bytes[at + 5] * 256 + bytes[at + 6];
      if (
        frame || length < 8 || w < 1 || h < 1 || Math.max(w, h) > edge ||
        (square && h !== w)
      ) {
        throw new Error("Invalid dimensions");
      }
      frame = true;
    }
    // Strip all application markers and comments, including EXIF, GPS, XMP and embedded thumbnails.
    const metadata = (marker >= 0xe0 && marker <= 0xef) || marker === 0xfe;
    if (!metadata) parts.push(bytes.subarray(start, next));
    at = next;
    if (marker === 0xda) {
      if (!frame) throw new Error("Scan before frame");
      scan = true;
      const scanStart = at;
      while (at < bytes.length - 1) {
        if (bytes[at] !== 255) {
          at++;
          continue;
        }
        let j = at + 1;
        while (bytes[j] === 255) j++;
        if (bytes[j] === 0 || (bytes[j] >= 0xd0 && bytes[j] <= 0xd7)) {
          at = j + 1;
          continue;
        }
        break;
      }
      parts.push(bytes.subarray(scanStart, at));
    }
  }
  if (!frame || !scan || !finished || at !== bytes.length) {
    throw new Error("Incomplete image");
  }
  const clean = new Uint8Array(parts.reduce((size, p) => size + p.length, 0));
  let offset = 0;
  for (const part of parts) {
    clean.set(part, offset);
    offset += part.length;
  }
  // Headers alone do not prove a valid image. Decode with bounded dimensions and decoder allocation.
  jpeg.decode(clean, {
    useTArray: true,
    formatAsRGBA: false,
    tolerantDecoding: false,
    maxResolutionInMP: 10,
    maxMemoryUsageInMB: 150,
  });
  return clean;
}
