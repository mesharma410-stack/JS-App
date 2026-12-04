# C2 native parity milestone 010 — tracker and packing (test only)

This branch retains the existing normalized public schema and Python/Vercel architecture. It adds stage read/write and Packing (Serial Add) using restricted SQL functions; no direct write grants to business tables. Original routes, stage order, remaining quantity, serial uniqueness, nonzero PPC/management cost permission, selected lines, stale stamps and Hold/Cancel guards are reflected. History retained as inactive rows; UI remains adapted, not identical. Extra safety limits: 500 serials/line, 2000/batch; future dates blocked. No source workbook, catalog or private GS backend committed.

## Owner steps (Neon test branch)
1. Verify backups and select the isolated child database, not production.
2. Run `010_preflight.sql`. If any prior function missing, apply only the absent earlier migration (007 then 008 then 009); these are not blindly rerunnable.
3. Once all preflight booleans are true, copy all of `010_tracker_and_packing.sql` to SQL Editor and run as owner. Transaction rolls back if it fails.
4. Run `010_preflight.sql` again. Tracker functions should be installed. Preview deploy this branch using the existing restricted test DATABASE_URL and ENABLE_TEST_PREVIEW=true. No production promotion.
5. Sign in as an authorized test user. Tracker page: enter exact saved WO number and route, load, select lines, stage update. For Fabrication Packing, select remaining lines, fill all serials, cost and warehouse/date, save. Dispatch stage is not physical Stock Out.

## Acceptance gates — not run against Neon
- [ ] Active stage lists and role/route scopes.
- [ ] Selected-line updates, no mixed-route access, stale concurrent stage update rejected.
- [ ] Hold/Cancel guard and approval race, no writes after approved lock.
- [ ] Packing all remaining serialized units, duplicate serial rollback (including across lines), over-receipt and stale stamp.
- [ ] Stock In Edit required for Packing, nonzero cost authorization, no cost in tracker response, report/stock balance reconciliation.
- [ ] Fabrication Dispatch before Packing blocked; stage after completed Packing permitted.
- [ ] Native PostgreSQL transaction tests, browser tests, performance testing.

## Still pending
Original full HTML/popup/filter/calendar parity, V2+ Work Order saves/withdrawals, allocated Bought Out receipts and edits/archives, Stock Out editing (create/reversal added in 011; unverified), receipt reversal, Pricing and sales targets, operational reports/import, PDF, email and profile, migration from real workbook and end-to-end security/load tests. Do not claim complete parity or deploy commercially on a test plan.
