SELECT
 to_regprocedure('public.c2_revise_wo(text,jsonb)') IS NOT NULL AS revisions_015,
 EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='products' AND column_name='source_model') AS supplier_alias_016,
 to_regprocedure('public.c2_company_master_batch(text,jsonb)') IS NOT NULL AS company_import_016,
 to_regclass('public.products_canonical_model_unique') IS NOT NULL AS canonical_unique_016,
 to_regprocedure('public.c2_fabrication_master_read(text,text,text,text,text,text)') IS NOT NULL AS fabrication_master_017;
