# Branch accounting and reconciliation

Use fictional data. Rebuild with Start-Veterinary.cmd to apply migrations through 0024. Sign in as an administrator or billing user. Open Finance & reports, or choose the same page in Operations desk. On phones use Desk section. Ctrl+K can find Bank reconciliation and General ledger. Branch-restricted billing users stay in the scoped desk.

## Review the books

1. Select the branch and date range. Financial statements shows income, expenses, net income, debit and credit totals. Account rows show opening balance, period activity and closing balance. A negative signed balance represents a credit. Figures come from recorded journal entries. Verify opening balances before interpreting results.
2. Search General ledger by account, source reference or source ID. For the financial statements and ledger, Export CSV retrieves the applied filter across pages, up to 10,000 rows. The export aborts if the data revision changes. Times in the export are ISO instants. Use the branch time zone to reconcile by local date.
3. Supplier balances uses goods received against purchase orders and subtracts returns at the originating branch. It includes all dates. Select Record payment to document a completed bank payment against the remaining balance. Use the same unique bank reference on retry. This records an internal entry only. A credit from a later return remains visible for review. Verify separately any supplier returns originating at a different branch.
4. An administrator can post an adjustment between two allowed accounts, for example Bank fees and Bank. Opening equity supports a documented opening balance. Keep control accounts in their source workflows. To correct a manual adjustment or supplier payment, choose Reverse posting, supply a new reference and record a reason. The original entry remains and an opposite journal entry is posted today. Bank matching is a separate review. If neither movement appeared at the bank, an administrator can select Clear reversal pair on the reversal in General ledger. Reopen pair restores both entries to the unmatched list before sign-off. Both actions require a reason.

## Reconcile the branch bank account

The evaluation uses one bank control account per branch and the branch currency. Use an opening statement line and corresponding documented opening entry if needed. Record deposits as positive and withdrawals as negative.

1. In Bank reconciliation, import or paste 1 to 200 plain CSV lines with an optional header. Each row needs an ISO date, unique bank reference and signed decimal amount. Use no quotes, thousands separators, commas in references, or currency symbols. The file limit is 64 KB. A rejected row cancels the entire batch.
2. Select Match postings on an open line. Search by reference or amount. Choose up to 50 available postings, including fees if applicable. Verify dates and references. The signed total must agree exactly. A refund's tax and revenue legs appear as one bank movement. Matching changes no journal amounts.
3. Review Unmatched postings and the counts through the selected end date. A zero difference alone is insufficient. Undo match releases all linked postings. Void line excludes an incorrect open statement row and retains the evidence. Import the corrected line. Reconciliation history is filtered by action date.
4. An administrator signs off a completed local day by entering the bank's actual closing balance and a source. The cumulative statement, book and entered balance must agree, with no outstanding or cross-cutoff matches. Sign-off locks bank activity through the date permanently. Cash close is separate.

Example for a fictional branch with a previously recorded interest credit and fee

```csv
date,reference,amount
2026-01-30,TEST-INTEREST-001,20.00
2026-01-30,TEST-FEE-002,-2.50
```

### Statement files and reporting currencies

The import dialog also accepts test camt.053.001.08 XML up to 64 KB. Each statement needs an IBAN or other account ID. Each booked entry needs a booking date, bank reference, positive amount in the branch currency and a debit or credit direction. The preview prefixes each reference with the final four account characters. Compare against the original, particularly if two accounts have the same suffix. Imports share the branch bank account and closing process. A mixed or pending batch must be reviewed separately.

In Financial statements or General ledger, expand **Export in another currency**, choose INR, AED, SAR or GBP, and enter target units per one branch currency unit. The CSV retains original figures, currency and manual rate. Converted figures round half away from zero to two decimals per field. They can differ from conversion of the grand total. Use this as a comparison report only.

These are internal evaluation books. The implementation does not initiate transfers, connect a bank feed, consolidate multiple currencies, certify financial statements or perform statutory filings. Multi-account bank feeds, accounts payable invoice matching beyond received goods, payroll disbursement and ERP synchronization remain external to the evaluation.

## Verification

The SQL rollback suite includes tests/accounting.sql. The API suite covers command replay, isolation and split matching. The browser suite includes a mobile posting, import, matching, undo and CSV export. Run scripts/run_browser_tests.py on an isolated demo with the browser test dependencies installed.
