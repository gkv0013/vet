import { readDraft, sealDraft } from "./visit-drafts";

export type DraftOwner = {
  tenant: string;
  user: string;
  branch: string;
  visit: string;
  patient: string;
  visitVersion: number;
  patientVersion: number;
};
export type DeviceDraft = { token: string; revision: string; payload: Blob };

function ownerId(owner: DraftOwner) {
  const { tenant, user, branch, visit, patient } = owner;
  if (![tenant, user, branch, visit, patient].every(value => value && !value.includes("/"))) {
    throw Error("Check the clinic, account and visit.");
  }
  return ["device-draft-v1", tenant, user, branch, visit, patient].join("/");
}

export function draftRevision(owner: DraftOwner) {
  const versions = [owner.visitVersion, owner.patientVersion];
  if (!versions.every(n => Number.isSafeInteger(n) && n > 0)) throw Error("Refresh the visit.");
  return versions.join("/");
}

export async function draftSlot(owner: DraftOwner) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(ownerId(owner)));
  return Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, "0")).join("");
}

export async function lockDeviceDraft(owner: DraftOwner, notes: Record<string, string>, pass: string): Promise<DeviceDraft> {
  const revision = draftRevision(owner);
  const token = crypto.randomUUID();
  const payload = await sealDraft([ownerId(owner),revision,token].join("/"), notes, pass);
  if (payload.size > 150000) throw Error("This draft is too large to reopen.");
  return { token, revision, payload };
}

export async function inspectDeviceDraft(owner: DraftOwner, item: DeviceDraft, pass: string) {
  const review = await readDraft([ownerId(owner),item.revision,item.token].join("/"), item.payload, pass);
  return { review, stale: item.revision !== draftRevision(owner) };
}

export function checkReplacement(current: DeviceDraft | undefined, expected: string | null) {
  if ((current?.token ?? null) !== expected) {
    throw Error("The device draft changed in another tab. Reopen the visit.");
  }
}

// The revision and random token are authenticated. Only ciphertext, a hashed key
// and these two metadata fields go into the store. No clinician key is retained.
export async function deviceDraft(
  owner: DraftOwner,
  change?: { expected: string | null; next: DeviceDraft | null },
): Promise<DeviceDraft | null> {
  const key = await draftSlot(owner);
  const db = await new Promise<IDBDatabase>((resolve, reject) => {
    const request = indexedDB.open("vet-consultations", 1);
    request.onupgradeneeded = () => request.result.createObjectStore("notes");
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(Error("Encrypted device storage is unavailable."));
  });
  try {
    return await new Promise<DeviceDraft | null>((resolve, reject) => {
      const txn = db.transaction("notes", change ? "readwrite" : "readonly");
      const store = txn.objectStore("notes");
      const request = store.get(key);
      let result: DeviceDraft | null = null;
      txn.onabort = () => reject(Error("Unable to access the encrypted device draft."));
      txn.oncomplete = () => resolve(result);
      request.onsuccess = () => {
        result = request.result ?? null;
        if (!change) return;
        try {
          checkReplacement(request.result, change.expected);
          result = change.next;
          if (result) store.put(result, key);
          else store.delete(key);
        } catch (error) {
          reject(error);
          txn.abort();
        }
      };
    });
  } finally {
    db.close();
  }
}
