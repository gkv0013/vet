# Multi-item purchasing

Migration 0036 groups ordinary purchase lines under an order for one supplier and one branch. The single-item order page remains available. Use fictional suppliers, batches and payment references for evaluation.

## From order to payment

1. In **Clinic operations**, choose the purchasing tab and check the branch and currency. Inventory staff or an administrator can start **New order**. Select the supplier, add up to 25 different active products, enter whole units and unit costs, then enter the order number and review the draft. Costs use the branch currency. The stored line values determine the final amount.
2. In **Approvals**, assigned reviewers record a decision on each applicable line. The branch purchase threshold applies to the order total, including individually smaller lines. The creator cannot review their own order. After review, an administrator approves the complete draft. Inventory staff or an administrator can cancel the entire draft with a reason.
3. Open **Receive items** and enter a delivery reference and note. Leave undelivered quantities at zero. For each delivered product enter the actual units, batch and expiry. Use another receipt when one product arrives in multiple batches. An invalid line rolls back the whole delivery. Stock, purchase quantities, inventory costs and supplier liabilities update together.
4. After all ordered units arrive, billing staff or an administrator must match the supplier bill against the exact net value received. Enter the actual supplier reference, amount and review note. The first positive line retains the reference and subsequent allocations use a line suffix. **Supplier balances** groups approved multi-item orders by supplier in this branch. The existing accounting pages retain the full ledger, including separate single-item purchases.
5. For returns, inventory staff or an administrator choose **Received batches** and select a returnable batch. Record the actual units and a unique return or credit reference. Returns reduce physical stock and supplier payable. An earlier bill stays in history. The order shows the original billed value and updated net amount. A return cannot exceed unreserved eligible stock or the unpaid value of that line. Pick binned units before returning them. Finance must review previously settled items and any required payment correction separately.
6. Under **Record payment**, verify an external payment before confirming it. Enter a new payment reference, review note and a partial or full amount. Allocation follows line order up to the outstanding amount. The bank book receives the individual postings, which can use the existing grouped reconciliation workflow. No money is transferred by this action. Review adjustments and reversals through Accounting.
7. Reopen the order for updated balances, review status, lots and grouped history. After a stale update, reselect the order from the list. Grouped approval, cancellation, returns and supplier bill matching belong to this tab. Existing stock issue, transfer, hold, picking and reconciliation screens continue to use the original lots and journals.

Each order uses one final supplier bill after delivery. Partial deliveries and partial payments are supported. Separate invoices for successive deliveries, supplier prepayments and external purchase transmission require separate processing.

## API and verification

Use the authenticated branch endpoints `POST /api/expansion/supply/query` and `POST /api/expansion/supply/command`. Use the [standard session, CSRF and command key](API_CONTRACT.md). Each request needs `branch` and `action`. Queries support `q` and `offset`. Read `orders`, `balances`, `suppliers` or `products`. For `lines`, `lots` and `history`, supply the order `id`.

| Command | Inputs |
| --- | --- |
| create | supplier, reference, lines with product, quantity and price |
| approve / cancel | order id and snapshot, plus note for cancellation |
| receive | id, snapshot, reference, note, lines with purchase line id, quantity, batch and through (expiry date) |
| return | id, snapshot, reference, note, lot, lot version and quantity |
| match / pay | id, snapshot, reference, note and amount. Payment also requires confirmed=true |

Pass the latest opaque snapshot returned by the order query without changing it. Creation returns the order ID. Later commands return an event ID and the order ID. The [SQL fixture](../tests/purchase_orders.sql) runs in the rollback-only PostgreSQL suite under a restricted role.
