import {expect,it} from "vitest";
import {reportFromLab} from "./lab-file";

const pet="01234567-0000-4000-b000-111111111111", order="01234567-0000-4000-b000-222222222222";
const packet = ["MSH|^~\\&|SIM|DEMO|VET|TEST|20261120120500||ORU^R01|DEMO-1|T|2.5.1","PID|1||"+pet,
  "OBR|1|"+order+"||T1^Test","OBX|1|NM|A^Example||1.25|units|0-1|H|||F"].join("\r");
it("preserves result values, flags, and identifiers in a review copy",()=>{
  const doc=reportFromLab(packet);
  expect(doc.subject.reference).toBe("Patient/"+pet);
  expect(doc.basedOn[0].reference).toBe("ServiceRequest/"+order);
  expect(doc.conclusion).toBe("A^Example · 1.25 · units · Range 0-1 · Flag H");
});
it("rejects incomplete, production, mixed-patient and non-final lab messages",()=>{
  for(const data of [packet.replace("|T|","|P|"),packet.replace(order,""),packet.slice(0,-1)+"P",packet+"\rPID|2",packet.replace("1.25","1.25~2")]) {
    expect(()=>reportFromLab(data)).toThrow();
  }
});
