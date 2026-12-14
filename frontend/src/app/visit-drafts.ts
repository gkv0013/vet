// Draft files have no patient identifier outside the authenticated ciphertext.
const text = new TextEncoder();
const header = text.encode("VET1");
const names = ["body","objective","assessment","plan"] as const;
export type VisitNotes = Partial<Record<(typeof names)[number],string>>;

async function draftKey(pass: string, salt: Uint8Array<ArrayBuffer>) {
  if (pass.trim().length < 12 || pass.length > 128) throw Error("Use a passphrase of 12 to 128 characters.");
  const source = await crypto.subtle.importKey("raw",text.encode(pass),"PBKDF2",false,["deriveKey"]);
  return crypto.subtle.deriveKey({name:"PBKDF2",hash:"SHA-256",salt,iterations:600000},source,
    {name:"AES-GCM",length:256},false,["encrypt","decrypt"]);
}
export async function sealDraft(context: string, input: Record<string,string>, pass: string) {
  const notes=Object.fromEntries(names.map(key=>[key,input[key] || ""]));
  if(!Object.values(notes).some(value=>value.trim())) throw Error("Write at least one note first.");
  const salt=crypto.getRandomValues(new Uint8Array(16));
  const iv=crypto.getRandomValues(new Uint8Array(12));
  const key=await draftKey(pass,salt);
  const data=await crypto.subtle.encrypt({name:"AES-GCM",iv,additionalData:text.encode(context)},key,
    text.encode(JSON.stringify({notes,created:Date.now()})));
  return new Blob([header,salt,iv,data],{type:"application/octet-stream"});
}
export async function readDraft(context:string, file:Blob, pass:string) {
  if(file.size>150000 || file.size<49) throw Error("Choose a Veterinary draft.");
  const bytes=new Uint8Array(await file.arrayBuffer());
  if(!header.every((v,i)=>bytes[i]===v)) throw Error("Choose a Veterinary draft.");
  const key=await draftKey(pass,bytes.slice(4,20));
  const data=await crypto.subtle.decrypt({name:"AES-GCM",iv:bytes.slice(20,32),additionalData:text.encode(context)},key,bytes.slice(32))
    .catch(()=>{throw Error("Check the passphrase, account, patient and visit.");});
  const doc=JSON.parse(new TextDecoder().decode(data));
  if(!Number.isSafeInteger(doc?.created) || !names.every(key=>typeof doc?.notes?.[key]==="string" && doc.notes[key].length<=10000))
    throw Error("This draft cannot be opened.");
  return {created:new Date(doc.created).toISOString(), notes:Object.fromEntries(names.map(key=>[key,doc.notes[key] as string]))};
}

// Extract matching source sentences locally. Do not change their wording.
export function relatedNotes(input:string,query:string) {
  const tokens=(s:string)=>new Set(s.toLowerCase().match(/[\p{L}\p{N}]+/gu) || []);
  const terms=tokens(query.trim().slice(0,120));
  if(!terms.size) return [];
  const parts=input.slice(0,40000).split(/\n+|(?<=[.!?؟])\s+/u).map(s=>s.trim()).filter(Boolean);
  const docs=parts.map(tokens);
  const weights=Array.from(terms,t=>[t,Math.log(1+docs.length/(1+docs.filter(d=>d.has(t)).length))] as const);
  return parts.map((sentence,i)=>({sentence,i,score:weights.reduce((sum,[word,w])=>sum+(docs[i].has(word)?w:0),0)}))
    .filter(p=>p.score>0).sort((a,b)=>b.score-a.score || a.i-b.i).slice(0,5);
}
