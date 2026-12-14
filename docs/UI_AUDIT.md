# Veterinary Workspace UI and mobile audit

## What changed

| Area | Finding | Change and repeatable check |
| --- | --- | --- |
| Navigation | A desktop sidebar can take many Tab presses to cross. The mobile drawer could lose focus when navigating backwards. | Skip to content focuses the work area. Tab and Shift+Tab stay in the open drawer. Escape returns to the menu trigger. |
| Operations desk | A horizontal list of sections hid later choices on phones. | A labelled section selector replaces the tab strip below 941 px. Finance pages also have persistent menu links and direct URLs. |
| Lists and filters | Two date fields, a currency total and long references compete for limited space. | Filters reflow, amounts wrap, cards stack and the finance list preserves labels. On narrow phones metrics become compact rows. |
| Attention queue and Continuing care | At 320 px, the two queues extended 24 px and 61 px beyond the viewport in Chromium. | The card grid now uses an explicit shrinkable column. On phones the name sits beside the patient illustration, details wrap below and the action has its own row. |
| Forms | A second scrollable container inside a dialog can obscure actions. | The dialog owns scrolling. Short screens release sticky controls. Inputs scale to 16 px and touch actions have more space. |
| Feedback | Financial commands can have similar amounts and different consequences. | Review the branch, reference, debit, credit or signed difference before posting. Matching stays disabled while totals differ. Validation leaves the dialog open. |
| Financial reporting | Displaying and adding decimal amounts through floating point can obscure small differences. | Decimal strings, integer subunits and cached currency formatters preserve the branch precision. CSV is revision checked. |
| Accessible use | Dense forms and icon controls need explicit labels, visible focus and predictable recovery. | The checks cover field names, keyboard focus, Escape, mobile navigation and dialog bounds. High-contrast selection and focus styles remain visible. |

## Automated coverage

Use an isolated demo with fictional data. The full workflow builds the production application in Docker and runs the API, database, restoration and Chromium suites. Run `python scripts/run_browser_tests.py` on an already running disposable stack. Browser tests create records. To repeat only the financial journey and route audit use `--only test_18_accounting_mobile_journey --only test_19_screen_matrix`. The independent test_07 journey covers the 60 register editors.

The responsive checks exercise 320 × 640, 390 × 844, 740 × 360 landscape, 768 × 1024, 1080 × 810, 1280 × 800 and 1440 × 960 CSS pixels. They enumerate the administrator's module directory, operation pages, masters and the desk. Each master editor and register form is opened. Sign-in, owner links, staff activation, registration, search, a patient chart, mobile matching and keyboard navigation are included. Browser workflows also exercise Arabic language switching and RTL persistence, permission differences, editing stale records and reconnecting.

The assertions check horizontal page and dialog overflow, controls outside reachable content, basic control names and selected end-to-end interactions. Intentional scrolling inside tables and tab strips is allowed. Full desktop register testing also verifies stored data after editing. The sign-off tests use an isolated SQL transaction and never close a user's real business day.

## Limits and follow-up

These are automated Chromium layout and workflow checks with a source review. They cannot establish usability on every device, translated clinical accuracy, WCAG conformance or readiness for a live hospital. Before rollout, test the actual mobile keyboards, browser zoom and screen readers used at the clinic, and observe a receptionist and billing user completing their daily work. Test Safari on iOS and Chrome on Android with long local-language names and the clinic's configured currency.

## Arabic regression coverage

The frontend tests check the register catalog and the display of amounts of time and support references. The Arabic browser journey checks sign-in, the inpatient board, mobile navigation, registration, tariffs, invoicing, the operations desk, the client register and the video room. It verifies that a translated option submits the same underlying value and that mixed Arabic and Latin input survives viewport changes. Test localized terms and reading order with fluent users on physical devices before rollout.
