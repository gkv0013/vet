import { expect, it } from "vitest";
import { readImage, lotSymbol } from "./local-media";

function sample(depth = 8, photo = "MONOCHROME2", syntax = "1.2.840.10008.1.2.1", frames = "1") {
  const file = [...new Uint8Array(128), 68, 73, 67, 77];
  const word = (v:number) => [v & 255, v >> 8];
  function element(group:number, key:number, vr:string, value:string | number[]) {
    const bytes = typeof value === "string" ? Array.from(new TextEncoder().encode(value)) : value;
    if (bytes.length % 2) bytes.push(vr === "UI" ? 0 : 32);
    const len = vr === "OW" ? [0,0,...word(bytes.length),0,0] : word(bytes.length);
    file.push(...word(group), ...word(key), vr.charCodeAt(0), vr.charCodeAt(1), ...len, ...bytes);
  }
  element(2, 16, "UI", syntax);
  element(40, 4, "CS", photo);
  element(40, 8, "IS", frames);
  for (const [key, n] of [[2,1],[16,1],[17,2],[256,depth],[257,depth],[258,depth-1],[259,0]])
    element(40, key, "US", word(n));
  element(0x7fe0, 16, "OW", depth === 8 ? [10,223] : [0,0,255,255]);
  return Uint8Array.from(file).buffer;
}

it("retains raw intensity and inverts MONOCHROME1", () => {
  expect([...readImage(sample()).values]).toEqual([10,223]);
  expect([...readImage(sample(16, "MONOCHROME1")).values]).toEqual([255,0]);
});
it("rejects truncated, compressed, colour and multi-frame studies", () => {
  for (const bad of [sample().slice(0,-1), sample(8,"RGB"), sample(8,undefined,"1.2.840.10008.1.2.4.50"), sample(8,undefined,undefined,"2")])
    expect(() => readImage(bad)).toThrow();
});
it("prints exact Code 39 data between start and stop marks", () => {
  const code = lotSymbol("A1")!;
  expect(code.width).toBe(87);
  expect(code.bars.length).toBe(20);
  expect(code.bars.slice(5,10).map(b=>b.width)).toEqual([3,1,1,1,3]);
  for (const invalid of ["", "a1", "AB 2", "A*", "汉", "0".repeat(25)]) expect(lotSymbol(invalid)).toBeNull();
});
