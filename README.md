# JS-App — Python / Neon migration preview

**Not production-ready.** The supplied FINAL_10_C2_REPORT_DOWNLOAD_FIX archive contains five replacement files only. The original full Apps Script backend has now been recovered privately; porting and verification remain incomplete. Exact supplied source is retained in `legacy/` for comparison; not served as the live UI. The preview implements nine read-only analytical Excel categories on a proposed normalized schema. It does not implement the operational write flows, original UI integration, full template import/export, Google Sheet migration, pricing/approval workflow, or load testing. Do not replace the existing app with it.

## Setup on a test branch
1. Rotate the previously shared Neon database password. Do not put connection strings in GitHub. Create a Neon development branch and execute `database/001_schema.sql` in SQL Editor on that branch. SQL creates tables only; no sample business rows.
2. Read [SECURITY.md](SECURITY.md). Create a separate restricted runtime role and apply `database/002_runtime_permissions.sql`, verify effective grants. Copy `.env.example` to `.env` locally and set `DATABASE_URL` to its test pooled connection string. Set `ENABLE_TEST_PREVIEW=true` only for synthetic data. Set `ADMIN_DATABASE_URL` locally only for account setup. `python -m venv .venv`, activate it, then `pip install -r requirements.txt`.
3. `python -m database.create_user`; use a unique password. In Neon SQL Editor assign the minimum user permissions using `database/grant_example.sql` as a template. Passwords are hashed; account disabling and access updates apply on the next request. Route permission names here are provisional until original access logic is ported.
4. `python -m unittest discover -s tests -v`; `flask --app api.index run`. Open http://127.0.0.1:5000. No business data is automatically imported; a report can legitimately have zero rows.
5. Vercel: import private GitHub repository, choose Flask framework (or Other if auto-detected), root directory repository root, add DATABASE_URL as a server-side Secret and ENABLE_TEST_PREVIEW=true for an isolated synthetic-data deployment only, deploy. Keep compute close to Neon Ohio (`cle1` if available). Use an authorized plan for business usage (Hobby is personal/non-commercial). Do not promote to production. Test `/api/health` (process status only), login, report permissions and Excel downloads.

## Password resets in Neon SQL Editor
After deploying the bcrypt-compatible backend, authorized database owners can use [database/003_reset_app_password.sql](database/003_reset_app_password.sql) to reset an existing application's password and failed attempts without local Python. Replace both placeholders privately; use 12–72 UTF-8 bytes and avoid the dollar-quote delimiter in the password. This preserves permissions and revokes old sessions. Do not commit filled-in SQL, passwords or password hashes. SQL Editor may retain query history. Existing scrypt accounts remain compatible. A newly created account still requires explicit permissions.

## C2 schema expansion (test branch only)
The full original source has been recovered privately. An additive schema foundation is available in [database/C2_SCHEMA_GUIDE.md](database/C2_SCHEMA_GUIDE.md). Execute 004 and 005 manually in the existing test database as owner; do not rerun 001/002 or change Vercel configuration just for this migration. The preview is still read-only; full C2 services and UI are not implemented.

## Synthetic report and read-only C2 API milestone
After 004/005 on the test child branch, run 006_seed_demo_inventory.sql once as owner on an empty synthetic inventory database. It refuses nonempty inventory tables and does not modify passwords. The da account gains Dashboard and Product Master View (preserving Edit). Check dashboard counts 5 physical, 2 free, 3 engaged and 2 critical free; search DEMO products and recheck Excel. This is a report fixture, not valid full operational history. New authenticated endpoints /api/c2/dashboard and /api/c2/products require page and route grants, omit financial fields, and perform no mutations. Original UI and operational write services remain pending.

## Functional workspace test milestone
After 006, run [007_workspace_permissions_and_writes.sql](database/007_workspace_permissions_and_writes.sql) once on the synthetic child branch. See [workspace testing guide](database/WORKSPACE_TEST_GUIDE.md). The new /workspace (also /) has dashboard, product edits, free Bought Out receipts, stock/work-order read pages, reports and controlled operator administration. /preview preserves the prior report preview. Original CSS, other operational workflows and production acceptance remain pending.

## GS Gallery parity milestone
See [C2 parity baseline](database/C2_PARITY_BASELINE.md). The workspace now includes the original palette, branded login, navy navigation and an editable original Work Order XLSX preview with model matching and cell-level validation. Upload never saves. No new SQL for this milestone; the earlier 007 still must be applied and tested. Full operational and visual parity remains pending.

## Work Order V1 foundation
After 007 passes, [008](database/008_wo_identity_and_v1.sql) adds separate fabrication identities, new order Version 1 creation and scoped saved-version reading. Follow [test guide](database/WORK_ORDER_V1_TEST_GUIDE.md). Original draft upload never saves by itself. Revision edits and full original workflows remain pending.

## C2 status and bounded report milestone
After 007 and 008 are verified, apply [009](database/009_status_workflow_and_indexes.sql) on the synthetic branch. See [acceptance guide](database/STATUS_WORKFLOW_TEST_GUIDE.md). Status request/approval/release code and product-lock protection are present; future workflow guards and live acceptance remain pending. Excel serialization uses write-only worksheets outside the database transaction. Do not launch commercially on Hobby.

## Architecture and caveats
Same-origin Flask API, short Psycopg connections to Neon pooled endpoint, PostgreSQL permission and session tables, direct binary XLSX response (no Google Drive, base64, or temp file). Larger than 4 MB is rejected with a filter prompt; large-report object storage is not implemented. No persistent background worker. Database row locks, transaction-level idempotency and revision checks must be implemented for operational writes before release. `legacy/Index.html` is unchanged, not a functional standalone UI; `api/index.py` serves an explicitly separate preview page. The proposed schema is not an authoritative mapping of the missing source.

## Required migration inputs
Privately recovered full deployed C2 source (all `.gs`, HTML and manifest files, including setup, inventory ledger, stock, work order, pricing, revision, packing/approval, audit and permission modules), sanitized backend workbook header/sample data, and report acceptance cases. Do not share passwords or live customer records unnecessarily. No existing production DB schema has been altered by this package.

## Native C2 operational test branch (010–012)
This branch adds native stage updates and serialized fabrication Packing, partial/complete dispatch with reversal, and allocated Stock In batch receipts. Existing schema retained. See [copy-paste Neon/Vercel handover](database/NEON_COPY_PASTE_010_012.md). This is not an exact UI or complete C2 migration. SQL/live tests pending; no production promotion.
