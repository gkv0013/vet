import {it,expect} from "vitest";
import {sealDraft,readDraft,relatedNotes} from "./visit-drafts";
import {arabicTitle} from "./navigation-ar";

it("binds an encrypted draft to the exact clinician, patient and visit",async()=>{
  const pass="fictional passphrase";
  const draft=await sealDraft("clinic/user/pet/visit",{body:"Private note",patient:"excluded"},pass);
  expect(await draft.text()).not.toContain("Private note");
  const recovered=await readDraft("clinic/user/pet/visit",draft,pass);
  expect(recovered.notes["body"]).toBe("Private note");
  expect(recovered.notes).not.toHaveProperty("patient");
  await expect(readDraft("clinic/user/pet/other",draft,pass)).rejects.toThrow();
  await expect(readDraft("clinic/user/pet/visit",draft,"wrong example passphrase")).rejects.toThrow();
});
it("locates verbatim passages without inventing new statements",()=>{
  expect(relatedNotes("First note. No change reported. Final note.","change")[0].sentence).toBe("No change reported.");
  expect(relatedNotes("No change.","other")).toEqual([]);
});
it("localises known titles and keeps unmatched labels",()=>{
  expect(arabicTitle("Reception")).toBe("الاستقبال");
  expect(arabicTitle("Prototype example")).toBe("Prototype example");
});
