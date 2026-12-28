# Diagnostic worklists and review

The optional Python 3.10+ client exchanges a restricted set of ServiceRequest and DiagnosticReport fields, and can suggest a study from a trusted QIDO-RS archive. Lab results and study matches always require clinical review. The client cannot sign a result, attach a study to a chart or retrieve image files.

## Deployment

Run from the repository root. The only dependency is the Python standard library. Keep the endpoint private and supply secrets through the service account environment.

| Setting | Scope |
| --- | --- |
| `VET_DIAGNOSTICS_ENABLED=yes` | Explicit client opt-in |
| `VET_DIAGNOSTICS_ORIGIN` | Client HTTPS origin without a path. The private gateway must route `/api/internal/diagnostics` to Rust. |
| `VET_DIAGNOSTICS_KEY` | Independent bearer secret shared by client and server, at least 32 printable ASCII characters without spaces |
| `VET_DIAGNOSTICS_TENANT`, `VET_DIAGNOSTICS_BRANCH`, `VET_DIAGNOSTICS_ACTOR` | Server-only UUIDs. The actor must be an active vet or nurse with branch access. |
| `VET_QIDO_URL` | Optional trusted HTTPS studies search endpoint, for example `https://archive.example/dicom-web/studies`. Use a separate host and omit URL credentials, query and fragment. |
| `VET_QIDO_KEY` | Separate read-only archive bearer secret with the same minimum length |

Use a dedicated private deployment for each clinic scope. The client disables proxies and redirects and uses 15-second socket timeouts. Archive searches include patient and accession identifiers in the query string. Disable query logging at the archive, load balancer and any intermediary. Protect diagnostic input and exported output with clinic access controls. Never pipe exported orders to ordinary logs.

## Lab exchange

1. Queue an eligible processing lab order in the clinic. Run `python -m bridge.diagnostics orders` for a count. The command reads pages of up to 40 ready jobs.
2. Run `python -m bridge.diagnostics orders --export` only with a trusted destination for standard output. This emits one JSON envelope per line with the job `id`, its integer `version` and a ServiceRequest under `resource`. Export leaves the job ready. Deduplicate by job ID and version at the receiving system.
3. Run `python -m bridge.diagnostics report` with one UTF-8 JSON envelope of at most 64 KiB on standard input. Preserve the job ID and version. Use the exported subject and put the **ServiceRequest resource ID** in the single `basedOn` reference. The report needs its own stable ID, final status, a text conclusion of 1–8000 characters, and priority `Routine`, `Urgent` or `Critical`. The supported subset excludes attachments and additional fields.

Example using fictional identifiers

```json
{
  "id": "11223344-5555-4444-8888-000000000001",
  "version": 1,
  "priority": "Routine",
  "resource": {
    "resourceType": "DiagnosticReport",
    "id": "lab.001",
    "status": "final",
    "subject": {"reference": "Patient/11223344-5555-4444-8888-000000000002"},
    "basedOn": [{"reference": "ServiceRequest/11223344-5555-4444-8888-000000000003"}],
    "conclusion": "Fictional training result"
  }
}
```

The server checks the actual job, source order, patient and version. Success prints `review`. The lab must verify the clinic's review queue before relying on an uncertain response. The same report and envelope can be replayed unchanged. Changed submissions using the same report ID are rejected.

## Imaging

Run `python -m bridge.diagnostics studies` for a count of acquired orders awaiting a study. Use `python -m bridge.diagnostics studies --sync` to query each eligible order in the configured archive. This requires the archive to store the clinic patient UUID as PatientID and the imaging order label as AccessionNumber.

The client issues a metadata-only HTTPS GET for exact `00100020` and `00080050`, requests `0020000D` (StudyInstanceUID) and asks for up to two records. It accepts a single matching DICOM JSON result with one value per required tag and a valid UID. An empty result leaves the order pending. Duplicate matches, mismatches, warnings, pagination links and unexpected media types stop the run. No image retrieval follows a match. A clinician must verify each UID suggestion before linking it.

Each submission commits independently. If a run exits with an error, check the clinic audit records for earlier successful submissions. Correct the source or configuration and repeat the worklist lookup. Already pending study suggestions are excluded on subsequent lookups.

Run `python -B -m unittest discover -s tests -p test_diagnostics.py` for simulated transport tests with no provider connections.
