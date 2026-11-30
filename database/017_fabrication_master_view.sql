-- 017: read-only Fabrication master grouped on four red fields.
-- Run after 016 on the isolated test branch. No fabrication or stock records removed.
BEGIN;
CREATE OR REPLACE FUNCTION public.c2_fabrication_master_read(p_hash text,p_q text,p_after text,p_type text,p_brand text,p_model text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; result jsonb;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 IF (SELECT count(*) FROM public.user_access_matrix WHERE username=actor AND permission IN ('Product Master','Route: Fabrication') AND access_level IN ('View','Edit'))<>2
 THEN RAISE EXCEPTION 'C2: Fabrication Product Master access required'; END IF;
 IF length(coalesce(p_q,''))>150 OR length(coalesce(p_after,''))>1000 OR length(coalesce(p_type,''))>150 OR length(coalesce(p_brand,''))>150 OR length(coalesce(p_model,''))>150 THEN RAISE EXCEPTION 'C2: Invalid master filter'; END IF;
 WITH grouped AS (
 SELECT jsonb_build_array(lower(trim(f.equipment_name)),coalesce(f.product_type,'Other'),lower(trim(f.brand)),public.c2_model_key(f.model))::text AS key,
    min(f.equipment_name) AS "Equipment name",coalesce(f.product_type,'Other') AS "Product type",min(f.brand) AS "Brand",min(f.model) AS "Model",
    count(*) AS "Work Order items",count(DISTINCT f.work_order_id) AS "Work Orders",count(DISTINCT f.size_capacity) AS "Size variants",
    min(f.size_capacity) AS "Example size",max(f.last_edited_at) AS "Last edited at"
 FROM public.fabrication_products f JOIN public.work_orders w USING(work_order_id)
 JOIN public.work_order_lines l ON l.line_id=f.work_order_line_id
 WHERE f.active AND w.active AND l.active AND strpos(lower(concat_ws(' ',f.equipment_name,f.brand,f.model,f.size_capacity)),lower(coalesce(p_q,'')))>0
    AND (coalesce(p_type,'')='' OR coalesce(f.product_type,'Other')=p_type)
    AND strpos(lower(f.brand),lower(coalesce(p_brand,'')))>0
    AND strpos(public.c2_model_key(f.model),public.c2_model_key(coalesce(p_model,'')))>0
 GROUP BY 1,3
 ), page AS (SELECT * FROM grouped WHERE key>coalesce(p_after,'') ORDER BY key LIMIT 51),
 visible AS (SELECT * FROM page ORDER BY key LIMIT 50)
 SELECT jsonb_build_object('rows',coalesce((SELECT jsonb_agg(to_jsonb(v)-'key' ORDER BY v.key) FROM visible v),'[]'::jsonb),
     'next',CASE WHEN (SELECT count(*) FROM page)>50 THEN (SELECT max(key) FROM visible) ELSE NULL END) INTO result;
 RETURN result;
END $fn$;
REVOKE ALL ON FUNCTION public.c2_fabrication_master_read(text,text,text,text,text,text) FROM PUBLIC,js_app_runtime;
GRANT EXECUTE ON FUNCTION public.c2_fabrication_master_read(text,text,text,text,text,text) TO js_app_runtime;
COMMIT;
