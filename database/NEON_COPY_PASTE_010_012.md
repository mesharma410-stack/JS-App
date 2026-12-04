# Copy-paste handover — Native C2 operational milestone (test branch)
The repository's main and live deployment have not been changed. This branch is a partial native migration of the supplied original Final 10C2 Apps Script behavior. It does not yet provide exact original UI or complete workflow parity.

## Step 1: Neon SQL Editor
Use the existing isolated JS-App-Test-Branch, database neondb, as the database owner. Confirm a recoverable backup. Never use production or the parent main database.
Open 010_preflight.sql and run it. It is read-only.
- If migration_007, migration_008, migration_009 are all true, skip old migrations.
- If a prior migration is absent, inspect the existing schema first, then apply only the absent 007, 008, 009 in sequence (not blindly rerunnable). Their guides specify synthetic fixture requirements. Do not rerun 006 against a nonempty database.
- When the three prior flags are true, paste the entire 010_012_native_workflows.sql and click Run. It seeds missing stage definitions without overwriting existing ones and creates restricted functions in one transaction. No new tables; no direct runtime business-table write grants.
- Rerun 010_preflight.sql. All nine function-existence flags should be true. Function existence is not execution acceptance.

## Step 2: Vercel
Use a Preview deployment of c2-native-parity-tracker. In Preview environment variables set ENABLE_TEST_PREVIEW=true and DATABASE_URL to the restricted, pooled js_app_runtime connection string for the isolated child branch (private). Keep owner credentials out of Vercel. Redeploy preview after changing environment variables. Do not promote to production.

## Step 3: Verify with synthetic records only
- Work Order Tracker: load a saved mixed-route Work Order; select a route and update selected rows. Verify Hold/Cancel and stale stamps.
- Stock In: load Work Order and route, select outstanding lines, enter partial or remaining quantity, one distinct serial per unit, unit cost, date and location. Free Bought Out receipt remains available.
- Packing: Fabrication route, choose Packing, select rows with remaining qty, supply all remaining serials. Requires Tracker Edit, Stock In Edit and Fabrication Edit. Nonzero cost requires PPC or authorized management. Test duplicates and rollback.
- Stock Out: choose exact WO and warehouse, select serials, save Partial or Complete. Verify Stock Book/report counts. Reverse whole dispatch via history and verify restored stock; Hold/Cancel blocks reversal.
- Try an operator without edit or with only one route. Test concurrent duplicate receipts/dispatch, stale versions and status changes.
- Verify existing reports and Work Order V1 still work.
No live database or browser acceptance is claimed by the author; new Python validation tests included. The updated embedded browser JS was syntax-checked, not tested for UI interactions.

## Pending
Original HTML/JS RPC parity, exact page layout, filters and dialogs, existing Work Order prefill/revisions V2+, version withdrawal, deletion, calendar and revision highlighting, Stock In edit/archive/reversal, free multi-line receipts, Stock Out edit, pricing and management dashboard, targets, profile, original four operational reports/templates/import, PDF and mail, normalized workbook migration and production security/load tests.
Do not promote until the remaining workflows and acceptance gates pass. No private workbook, customer data, database credentials or complete private GS source are included. Vercel Hobby is not a commercial production deployment.
