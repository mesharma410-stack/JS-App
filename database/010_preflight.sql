-- Read only. Select the isolated test branch in Neon console before running.
SELECT current_database() AS database_name,
 to_regprocedure('public.c2_product_write(text,text,text,bigint,text,text,text,text,text)') IS NOT NULL AS migration_007,
 to_regprocedure('public.c2_save_new_wo(text,jsonb)') IS NOT NULL AS migration_008,
 to_regprocedure('public.c2_status_write(text,text,text,text,text,text)') IS NOT NULL AS migration_009,
 to_regprocedure('public.c2_tracker_read(text,text,text)') IS NOT NULL AS tracker_read_010,
 to_regprocedure('public.c2_tracker_write(text,jsonb)') IS NOT NULL AS tracker_write_010,
 to_regprocedure('public.c2_dispatch_candidates(text,text,text)') IS NOT NULL AS dispatch_read_011,
 to_regprocedure('public.c2_dispatch_write(text,jsonb)') IS NOT NULL AS dispatch_write_011,
 to_regprocedure('public.c2_receipt_candidates(text,text,text)') IS NOT NULL AS receipt_read_012,
 to_regprocedure('public.c2_receive_allocated(text,jsonb)') IS NOT NULL AS receipt_write_012;
