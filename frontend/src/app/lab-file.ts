// Test-mode HL7 v2.5.1 ORU^R01 with a single patient and order.
// Build a review copy only. The server still binds and validates the import.
export function reportFromLab(data:string) {
  function fail():never {
    throw Error("Expected one test ORU^R01 with a patient UUID, placer order UUID and final observations.");
  }
  if (!data || data.length > 60000 || /[\u0000-\u0009\u000b\u000c\u000e-\u001f\ufffd]/.test(data)) fail();
  const [msh, pid, obr, ...observations] = data.trimEnd().split(/\r\n?|\n/).map(row=>row.split("|"));
  const identifier = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
  if (msh[0] !== "MSH" || msh[1] !== "^~\\&" || !/^ORU\^R01(?:\^ORU_R01)?$/.test(msh[8]) ||
      !msh[9] || !/^[A-Za-z0-9.-]{1,64}$/.test(msh[9]) || msh[10] !== "T" || msh[11] !== "2.5.1" ||
      pid?.[0] !== "PID" || !identifier.test(pid[3]) ||
      obr?.[0] !== "OBR" || !identifier.test(obr[2]) || !obr[4]?.trim() ||
      (obr[25] && obr[25] !== "F") || !observations.length || observations.length > 100) fail();
  const rows = observations.map((o,i)=>{
    if (o[0] !== "OBX" || o[1] !== String(i+1) || !["NM","ST","TX"].includes(o[2]) ||
        !o[3]?.trim() || !o[5]?.trim() || o[11] !== "F" || o.slice(3,9).some(v=>/[~\\]/.test(v)) ||
        (o[2] === "NM" && !/^[+-]?\d+(\.\d+)?$/.test(o[5]))) fail();
    return [o[3], o[4], o[5], o[6], o[7] && "Range " + o[7], o[8] && "Flag " + o[8]].filter(Boolean).join(" · ");
  });
  const conclusion = rows.join("\n");
  if (conclusion.length > 8000) fail();
  return {
    resourceType:"DiagnosticReport", id:msh[9], status:"final", code:{text:obr[4]},
    subject:{reference:"Patient/" + pid[3].toLowerCase()},
    basedOn:[{reference:"ServiceRequest/" + obr[2].toLowerCase()}], conclusion
  };
}
