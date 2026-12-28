# Encrypted visit drafts

The visit consultation editor supports an explicit encrypted device copy. Open the visit while connected and have the consultation editor ready. A network connection is needed for sign-in, loading a visit, opening the server record and submitting a consultation.

## Save and recover

1. Enter consultation notes and expand **Offline draft and note search**. On a private device choose a passphrase of 12 to 128 characters and select **Save encrypted device draft**. Wait for confirmation. Later edits require an explicit replacement with the same passphrase.
2. The device copy survives refresh and reopening while browser storage remains available. To recover, open the same branch, clinic, account, patient and visit. In a blank consultation enter the passphrase and choose **Inspect device draft**. Review the creation time and each field, then select **Use in blank note**.
3. Review the notes after connectivity returns and select **Save** to submit through the existing authenticated consultation workflow. The online indicator reflects the browser's network state. A server response confirms a successful save. Reconnection alone never uploads notes.
4. If someone changed the visit or patient, or a consultation already exists, compare the notes manually. The visit banner offers a read-only preview for an existing consultation. Resolve differences through the normal revision or signed clarification workflow.
5. The encrypted device copy remains until explicitly removed or browser storage is cleared. After verifying the server record, inspect the device copy and re-enter the passphrase to delete it. This leaves the server record intact.

## Limits and verification

IndexedDB holds one encrypted copy per visit context. The stored data comprises a hashed lookup key, random token, visit and patient version numbers, and encrypted history, examination, assessment, plan and creation time. Encryption uses the same Web Crypto routine as exported drafts. Version and account context are authenticated with the ciphertext. Replacement and deletion check the current token in a single storage transaction to avoid overwriting another tab's changes.

There is no passphrase recovery, automatic saving, patient chart cache, offline app startup or queued clinical posting. Private browsing, storage eviction and clearing site data can remove drafts. If local storage is unavailable, use the separate encrypted file export where Web Crypto is available. Exported files retain their existing format.

New visit-linked consultations from this editor send `visitVersion` and `patientVersion` together on `POST /api/work/encounter`. The API checks both against the arrived visit and patient inside the posting transaction. Conflicts leave the copy available for review. Older clients can still submit the original request shape. Command receipts and clinical authorization remain in the original workflow.

Run `npm test -- src/app/device-drafts.spec.ts src/app/visit-drafts.spec.ts` in the frontend and `cargo test consultation_versions_are_a_pair_for_new_encounters_only` in the backend. For a manual check with fictional data, disconnect after opening the editor, save a device copy, reconnect and refresh. Verify the preview before saving, then check that a second tab with a stale copy cannot replace a newer one.
