SELECT
 to_regprocedure('public.c2_product_write(text,text,text,bigint,text,text,text,text,text)') IS NOT NULL AS product_007,
 to_regprocedure('public.c2_save_new_wo(text,jsonb)') IS NOT NULL AS wo_008,
 to_regprocedure('public.c2_status_write(text,text,text,text,text,text)') IS NOT NULL AS status_009,
 to_regprocedure('public.c2_tracker_write(text,jsonb)') IS NOT NULL AS tracker_010,
 to_regprocedure('public.c2_dispatch_write(text,jsonb)') IS NOT NULL AS dispatch_011,
 to_regprocedure('public.c2_receive_allocated(text,jsonb)') IS NOT NULL AS receiving_012,
 to_regprocedure('public.c2_price_write(text,jsonb)') IS NOT NULL AS pricing_014,
 to_regprocedure('public.c2_revise_wo(text,jsonb)') IS NOT NULL AS revisions_015,
 to_regprocedure('public.c2_fabrication_review(text)') IS NOT NULL AS duplicate_review_015;
