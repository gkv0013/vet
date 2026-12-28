# Payroll and bank controls

Migration 0031 extends the contract and statement workflows. Administrators manage payroll, account closing, foreign exchange and branch transfers. Billing staff can view bank accounts, assign postings and match statement lines. Every query and posting checks branch access. Use fictional data during evaluation.

## Configure and post a payroll

1. Create the employee contract in **Clinic operations → Contracts & pay**. Enter an hourly amount, regular hours per pay period, an overtime multiplier and a base employee withholding percentage.
2. Open **Contract changes** to select a contract and record new terms. The table shows the most recent scheduled revision. The effective date must move forward within the original term. Revisions cannot rewrite a draft or posted payroll period. A renewed contract can begin after the original contract expires.
3. In **Payroll rules**, create contribution codes for the branch. Each code applies to all employees at that branch starting on the indicated date. A later rule with the same code replaces the prior rates prospectively. Set both rates to zero to end a code. Use separate non-overlapping codes for marginal bands. Each rule applies its employee and employer percentages to the portion of gross between the lower and upper limits. Base withholding applies separately to the full gross. Do not configure the same deduction twice.
4. Approve timecards, then prepare a payslip from **Contracts & pay**. The start of the shift in the branch's time zone decides its date. A shift spanning midnight is assigned entirely to its start date. Split periods at effective changes and review the regular-hours threshold for each period. The configured threshold applies in full to each period. A draft reserves approved hours and freezes the rule references. Cancelling releases the hours. An overlapping payroll requires resolving the existing draft first.
5. Review and post in **Payroll**. Gross wages include overtime. The journal credits payroll clearing for net wages and payroll deductions payable for base withholding and employee contributions. Employer contributions create their own expense and payable. The rule amounts and country context remain attached to the payslip.
6. Choose a local-currency bank account, then select the posted slip under **Payroll settlements**. Record each confirmed external payment separately using its exact amount and a unique reference. The supported amounts are net wages, employee deductions and employer contributions. Each can be recorded once while active. These actions write journal entries only. The app sends no bank instruction.
7. If a recorded transfer never reached the bank, select it under **Payment corrections**. Confirm non-settlement and enter a new reference. The app reverses and offsets the original posting, reopening the corresponding liability. The original and correction remain auditable. A matched payment or closed period blocks the correction. Use the actual receipts and accounting review process for a payment that reached a bank.

For example, four approved hours at 100 with a three-hour threshold and a 1.5 multiplier give gross pay of 450. With 10% base withholding and one contribution band from 50 to 350 at employee 5% and employer 10%, the employee receives 390, employee deductions total 60, and employer cost is 480.

This is a configurable period-based calculation. It does not supply jurisdiction-specific rates, employee exemptions, annual cumulative tax logic, filings, bank file submission or statutory certification. Have the clinic's payroll team validate configured rules before operational use.

## Reconcile a bank account

- Set up account aliases, currency conversion rates and CSV imports under **Clinic operations → Bank feeds**. Each line retains its native amount, rate, branch amount and source. Rates use branch currency per foreign unit.
- Choose an account, then a posting. Assign it independently or choose an open statement line and match. Standard matching requires an exact signed amount. Existing grouped matching remains in **Operations desk**. Assigned postings cannot be matched under another account. The selected account balance includes explicitly assigned postings and postings matched to that account's statement lines. Unassigned postings remain visible in the branch bank book.
- For a confirmed foreign settlement, select a posting and an open account line. Enter the signed original amount and the local statement amount less the signed carrying amount. A positive difference creates a realized gain. A negative difference creates a realized loss. Both movements reconcile atomically to one line. Do not classify fees, partial settlements or missing receipts as exchange differences. For a mistaken realization, unmatch in the desk, reverse the adjustment and offset the correction before recalculating.
- For account closing, select a completed date and refresh. Check that assigned book items and statement lines reconcile without open or cross-period matches. Confirm the closing balance in the bank's original currency. Closed dates cannot acquire new imports, assignments or changes to matched lines. The separate branch-wide close still checks unassigned items and all accounts.
- **Branch transfers** records both legs of a confirmed transfer between two authorized branches using the same currency and local business date. The branch ledgers retain the interbranch receivable and payable. Consolidated balances show the eliminated debit, credit and closing amounts for those paired accounts. A missing closing rate keeps the affected totals blank. Corrections offset both legs atomically. Transfers across currencies and arbitrary intercompany sales need separate review.

## API and verification

Use POST `/api/expansion/finance/query` and POST `/api/expansion/finance/command` with the session CSRF header and an authorized branch UUID. Use a unique idempotency key for each new command. Retry the identical body and key after an uncertain network result. Reference amounts and rates use decimal units. Dates are local ISO calendar dates.

| Read action | Related write actions |
| --- | --- |
| accounts, closings | accountClose |
| postings, statements | assign, match, realize |
| contracts, contributions | amendContract, contribution |
| payouts, payments | payNet, payDeductions, payEmployer, correctPayment |
| transfers | interbranch |

The SQL fixture in `tests/finance_v2.sql` runs under the non-bypass role in the rollback-only operations runner. It exercises London and India calendar boundaries, contract changes, gross-to-net journal balancing, duplicate payments, reversals, account close safeguards, realized FX, branch elimination and tenant isolation.
