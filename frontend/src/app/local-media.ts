// Narrow preview profile for fictional, single-frame DICOM Part 10 files.
// Reject ambiguous or unsupported encodings rather than guessing pixel values.
export const maxStudyBytes = 24 * 1024 * 1024;
export function readImage(data: ArrayBuffer) {
  const v = new DataView(data);
  function fail(): never {
    throw new Error("Use a single uncompressed, unsigned 8- or 16-bit monochrome DICOM file (Explicit VR Little Endian, up to 24 MB).");
  }
  if (v.byteLength < 144 || v.byteLength > maxStudyBytes || v.getUint32(128) !== 0x4449434d) fail();
  const word = (at: number) => v.getUint16(at, true);
  const text = (at: number, n: number) =>
    new TextDecoder("ascii").decode(new Uint8Array(data, at, n)).replace(/[\x00 ]+$/, "");
  const fields = new Map<number, number>();
  let syntax = "", photo = "", frames = "1", seenFrames = false;
  for (let pos = 132, count = 0; pos + 8 <= v.byteLength && count < 20000; count++) {
    const tag = word(pos) * 65536 + word(pos + 2);
    const vr = text(pos + 4, 2);
    if (!/^[A-Z]{2}$/.test(vr)) fail();
    const wide = /^(OB|OD|OF|OL|OV|OW|SQ|SV|UC|UN|UR|UT|UV)$/.test(vr);
    if (wide && (pos + 12 > v.byteLength || word(pos + 6))) fail();
    const size = wide ? v.getUint32(pos + 8, true) : word(pos + 6);
    pos += wide ? 12 : 8;
    if (size % 2 || pos + size > v.byteLength) fail();
    if (tag === 0x00020010) {
      if (vr !== "UI" || size > 64 || syntax) fail();
      syntax = text(pos, size);
      if (syntax !== "1.2.840.10008.1.2.1") fail();
    } else if (tag === 0x00280004) {
      if (vr !== "CS" || size > 16 || photo) fail();
      photo = text(pos, size);
      if (!["MONOCHROME1", "MONOCHROME2"].includes(photo)) fail();
    } else if (tag === 0x00280008) {
      if (vr !== "IS" || size > 12 || seenFrames) fail();
      frames = text(pos, size);
      seenFrames = true;
    } else if ([0x280002, 0x280010, 0x280011, 0x280100, 0x280101, 0x280102, 0x280103].includes(tag)) {
      if (vr !== "US" || size !== 2 || fields.has(tag)) fail();
      fields.set(tag, word(pos));
    } else if (tag === 0x7fe00010) {
      const height = fields.get(0x280010) ?? 0, width = fields.get(0x280011) ?? 0;
      const allocated = fields.get(0x280100) ?? 0, stored = fields.get(0x280101) ?? 0;
      const pixels = width * height, length = pixels * (allocated / 8);
      if (!syntax || !photo || frames !== "1" || fields.get(0x280002) !== 1 ||
          !height || !width || width > 4096 || height > 4096 || pixels > 8_388_608 ||
          ![8,16].includes(allocated) || !stored || stored > allocated ||
          fields.get(0x280102) !== stored - 1 || fields.get(0x280103) !== 0 ||
          !(vr === "OW" || (vr === "OB" && allocated === 8)) || size !== length + length % 2) fail();
      const mask = 2 ** stored - 1;
      const values = new Uint8ClampedArray(pixels);
      for (let i = 0; i < pixels; i++) {
        const sample = allocated === 8 ? v.getUint8(pos + i) : word(pos + 2 * i);
        const grey = (sample & mask) * 255 / mask;
        values[i] = photo === "MONOCHROME1" ? 255 - grey : grey;
      }
      return {width, height, values};
    }
    pos += size;
  }
  return fail();
}

// Code 39 narrow/wide elements, using the original batch verbatim.
export function lotSymbol(batch: string) {
  if (!/^[A-Z0-9.-]{1,24}$/.test(batch)) return null;
  const symbols = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-.*";
  const widths = [
    52,289,97,352,49,304,112,37,292,100,
    265,73,328,25,280,88,13,268,76,28,
    259,67,322,19,274,82,7,262,70,22,
    385,193,448,145,400,208,133,388,148,
  ];
  let x = 12;
  const bars = [];
  for (const char of "*" + batch + "*") {
    const pattern = widths[symbols.indexOf(char)];
    for (let n = 8; n >= 0; n--) {
      const width = pattern & (1 << n) ? 3 : 1;
      if (!(n % 2)) bars.push({ x, width });
      x += width;
    }
    x++;
  }
  return { bars, width: x + 11 };
}
