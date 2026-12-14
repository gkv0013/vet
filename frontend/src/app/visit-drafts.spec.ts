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

import { reviewPassages } from "./visit-drafts";
it("permits verbatim extracts only and cleans up the on-device session",async()=>{
  const abort=new AbortController();
  let raw="[1,0,1]", closed=0;
  const model={availability:async()=>"available",
    create:async()=>({prompt:async()=>raw,destroy:()=>{closed++;}})};
  const input="Source one. Source two.";
  expect(await reviewPassages(input,abort.signal,model)).toEqual([
    {number:1,text:"Source one."},{number:2,text:"Source two."}]);
  for(raw of ["untrusted prose","[99]","[-1]","[0.1]",'["a"]'])
    await expect(reviewPassages(input,abort.signal,model)).rejects.toThrow();
  expect(closed).toBe(6);
  abort.abort();
  await expect(reviewPassages(input,abort.signal,model)).rejects.toThrow();
  await expect(reviewPassages(input,new AbortController().signal,{...model,availability:async()=>"downloadable"})).rejects.toThrow();
});
