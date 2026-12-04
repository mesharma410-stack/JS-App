# 013–015 test preview handover
Do not merge this draft to main or promote to production. The original GAS UI has not been fully ported.

1. In Neon SQL Editor select JS-App-Test-Branch, neondb, owner. Verify a backup.
2. Run 013_015_preflight.sql. First six flags (007 through 012) must be true. If false, stop and verify the absent migration prerequisites. Do not reapply old fixture or schema blindly.
3. Paste all of 013_015_native_parity.sql and run. It replaces/creates restricted functions, does not delete records or create tables. 013–015 in one transaction.
4. Rerun preflight: all nine flags should be true. This verifies names only, not correct execution.
5. Product Excel requires Product Master, Report, Report: Product Master and Route: Bought Out. View allows download, Edit on all four permits validation/apply. Assign through Superadmin or database owner for the test user; no automatic grant.
6. Redeploy latest c2-native-parity-tracker preview. Existing DATABASE_URL and ENABLE_TEST_PREVIEW unchanged. Pricing and Management Pricing Dashboard appear for their granted users (management needs both routes); saved revision editor requires both material routes and Work Orders. Do not promote.
7. Test synthetic records: all dashboard counts versus Stock Book, KPI drilldowns, grouped units, date ranges, product export validation and apply (stale/duplicate/formula errors), both routes, locked revisions, immutable snapshots, packing and dispatch, revision conflicts, null/zero pricing, unauthorized users. SQL and Python are unexecuted here; JS syntax check only. Local git network unavailable. Existing 013–015 functions may be safely replaced by this script on test branch; older 007–012 are not blindly rerunnable.

Remaining: exact original HTML, modal/filters/CSV parity, date-filtered recent dispatch, dashboard export, product master editable created date and exact cell errors, old-version restore/withdraw, email/PDF, full WO history/calendar, Stock In edit/reversal and free multi-line, Stock Out edit, four original operational report formats (Stock In and Flow download-only), pricing management purchase insights, executive targets, profile, real data migration, browser and PostgreSQL/concurrency testing. Some original features have been deliberately left read-only until the correct rules can be implemented safely.
