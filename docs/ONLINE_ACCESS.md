# Online booking and video

## Offer verified appointments

1. Publish the clinician's shift for the branch. Check the clinic time zone and the resources used by appointments. Enable the [private dispatch client](OUTBOUND.md) for this branch and verify its email route with fictional accounts.
2. An administrator opens **Publish or rotate link**, checks **Allow new clients to choose a slot and verify by email**, confirms the publication and shares the public clinic link. Leaving this option unchecked keeps the reception request form. Rotation or withdrawal invalidates pending links for the older publication.
3. A visitor chooses a date, a published time and species, supplies owner and animal names, email and visit reason, then permits contact. They can also leave the time unselected and send an enquiry to reception.
4. Dispatch claims the verification once. Use the emailed link within 20 minutes of the request. Opening the page only displays details. Selecting **Confirm appointment** checks capacity again. A successful confirmation creates the owner, animal and confirmed consultation together. A second confirmation returns the original result while the link remains valid.
5. Existing email addresses and species that have since been disabled require reception review. A conflict leaves the request open for staff. The confirmation code never grants chart or billing access. Review unresolved leads even after a delivery failure.

### Public API

Post JSON to `/api/clinic/public`. Supply the public clinic `code` for `page`, `slots` and `reserve`. An enabled page includes the branch time zone, earliest and latest dates and species. The `slots` action takes `day` in YYYY-MM-DD format. It returns up to 200 available times for the selected date within the next 60 days.

Send `reserve` with `shift` and `starts` exactly as returned, `day`, `species`, `name`, `contact`, `animal`, `reason`, `consent=true` and a new UUID `key`. Retry the same request with the same key. A verification response leaves the slot available. Use the **private emailed code** for `page` and `confirmBooking` with `confirm=true`. Keep these codes out of logs and analytics.

## Route video through TURN

The default WebRTC setup uses direct connections. For remote calls configure a compatible TURN server with shared-secret time-limited authentication. Configure the API with the following settings.

| Setting | Purpose |
| --- | --- |
| `VET_TURN_URLS` | Comma-separated list of up to six TURN endpoints, for example `turns:relay.example.org:5349?transport=tcp` |
| `VET_TURN_SECRET` | Random shared secret of at least 32 characters, injected into the API and relay only |
| `VET_TURN_RELAY_ONLY` | Set to `true` to require the relay for both participants |

Only the veterinarian assigned to a planned or active call and a guest holding its valid unused invitation can request credentials. Each credential lasts one hour. A missing or incomplete relay configuration with relay-only mode enabled prevents call setup.

Use HTTPS, synchronize clocks and test authorized calls from separate networks with synthetic audio and video. Verify connection failure when the required relay is unavailable, refusal of spent invitations and camera shutdown on leaving. The included stack does not provision a TURN host.
