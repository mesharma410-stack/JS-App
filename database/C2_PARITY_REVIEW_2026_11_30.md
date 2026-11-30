# C2 parity review — 30 November 2026
Reference: supplied original Index HTML (3238 lines) and Apps Script (4256 lines); latter ends at C1 helpers, earlier full C2 source additionally includes status approvals, mail, withdrawal, profile, calendar and targets. Do not assume absent from current upload means retired.

| Area | Current preview change | Remaining |
|---|---|---|
| Dashboard | Filtered physical/free/engaged/critical details, quantity charts, receipt period, oldest/free equipment, engaged, recent dispatch and tracker summary | Original exact layout, independent dispatch filters, Excel summary, searchable exact dropdowns, drilldown modal and notes |
| Product Master | Full active XLSX export, hidden keys, validation rollback and transactional apply; Report and Product Master rights | Original insights charts, product filters, editable created date, exact popup and Excel cell annotations |
| Work Orders | Previous V1, upload, status workflow | Existing prefill and version writes, JSON import, mail/history, duplicate checker, PDF, withdrawal, creation history |
| Tracker | Previous stages/packing; candidate search | Exact UI, revision highlights, CSV, all routes dashboard |
| Stock In | Bought Out only UI, pending WO search, outstanding rows | Database restriction added in 014; C2 requires exact serials and mandatory new cost; free multi-line, edit/reversal, exact original cards |
| Stock Out | Candidate search, existing partial/complete and reversal | Auto select complete UI, full filters/edit and grouped dispatch |
| Stock Book | Filters, cards, paginated serial details | Group mode, exact dropdowns and CSV |
| Reports | Prior nine reports, Product Master template added | Four operational formats/validated stock-out update; Stock In and Flow download only |
| Pricing | Pricing read/write, route and status guard, weighted receipt cost, revision checks; basic management summary and filters | Original exact layout, purchase analysis, sales targets, calendar, full finance reconciliation |
| Other | Existing login/access | Profile, exact original HTML parity and browser acceptance |

Migration 013 only adds grant support for Report: Product Master. Admin must explicitly grant Report and Report: Product Master, plus Bought Out and Product Master (View for download; Edit all four for validation/apply). Existing CreatedAt is protected, unlike GAS date edit; 200 changed rows per batch is an intentional preview constraint. Validation uses a savepoint and rolls back DB changes. No source attachments or credentials published. SQL, Python and browser interaction tests not executed here. JS syntax checked. Do not merge draft until parity and live tests pass.