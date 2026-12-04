-- 016–017 combined. Run only on isolated JS-App-Test-Branch after 013–015.
-- Transaction rolls back on conflict; no data deletion. Use this OR individual 016, 017.
BEGIN;
-- 016: supplier model aliases and validated company master import.
-- Isolated preview branch; no deletion or company data embedded in source.

SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='120s';
DO $guard$ BEGIN IF to_regprocedure('public.c2_revise_wo(text,jsonb)') IS NULL THEN RAISE EXCEPTION 'Apply 013–015 first'; END IF; END $guard$;
CREATE OR REPLACE FUNCTION public.c2_model_key(v text) RETURNS text
LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog
AS $fn$ SELECT upper(regexp_replace(normalize(trim(v),NFKC),'\s+','','g')) $fn$;
ALTER TABLE public.products ADD COLUMN IF NOT EXISTS source_model text NOT NULL DEFAULT '';
UPDATE public.products SET source_model=regexp_replace(normalize(trim(model),NFKC),'\s+','','g') WHERE source_model='' AND model<>'';
-- Existing canonical models remain unchanged to protect old snapshots.
CREATE INDEX IF NOT EXISTS products_source_model_idx ON public.products(public.c2_model_key(source_model)) WHERE active;
CREATE UNIQUE INDEX IF NOT EXISTS products_canonical_model_unique ON public.products(public.c2_model_key(model)) WHERE active AND public.c2_model_key(model)<>'';
CREATE OR REPLACE FUNCTION public.c2_product_write(p_hash text,p_action text,p_id text,p_version bigint,
 p_name text,p_type text,p_brand text,p_model text,p_size text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; ident text; base text; expanded text; n integer:=1; raw_model text; suffix text; old_model text; old_source text;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 PERFORM public.c2_require_edit(actor,'Product Master');
 PERFORM public.c2_require_edit(actor,'Route: Bought Out');
 IF p_action NOT IN ('create','update','archive') THEN RAISE EXCEPTION 'C2: Invalid product operation'; END IF;
 LOCK TABLE public.products IN SHARE ROW EXCLUSIVE MODE;
 IF p_action<>'create' THEN
   PERFORM 1 FROM public.products WHERE product_id=p_id AND active AND row_version=p_version FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'C2: Product changed or missing. Refresh and retry'; END IF;
   IF EXISTS (SELECT 1 FROM public.work_order_lines l JOIN public.work_orders w ON w.work_order_id=l.work_order_id
      WHERE l.product_id=p_id AND l.active AND (NOT w.active OR lower(trim(w.status)) IN ('hold','held','cancel','cancelled','canceled'))) THEN
     RAISE EXCEPTION 'C2: Product belongs to a locked work order';
   END IF;
 END IF;
 IF p_action='archive' THEN
   PERFORM public.c2_require_edit(actor,'Delete Products');
   IF EXISTS (SELECT 1 FROM public.stock_receipts WHERE product_id=p_id)
      OR EXISTS (SELECT 1 FROM public.work_order_lines WHERE product_id=p_id) THEN
     RAISE EXCEPTION 'C2: Product has inventory or work order history and cannot be archived';
   END IF;
   UPDATE public.products SET active=false,row_version=row_version+1,last_edited_by=actor,
      last_edited_at=now(),last_change='Archived' WHERE product_id=p_id;
   ident:=p_id;
 ELSE
   p_name:=trim(p_name); p_brand:=trim(p_brand);
   p_model:=regexp_replace(normalize(trim(p_model),NFKC),'\s+','','g');
   IF p_name IS NULL OR length(p_name) NOT BETWEEN 1 AND 200 OR p_brand IS NULL OR length(p_brand) NOT BETWEEN 1 AND 100
      OR p_model IS NULL OR length(p_model) NOT BETWEEN 1 AND 100 OR p_size IS NULL OR length(p_size)>200
      OR p_type NOT IN ('STD','Spare','Other') THEN RAISE EXCEPTION 'C2: Enter valid equipment, brand, model and product type'; END IF;
   raw_model:=p_model;
   IF p_action='update' THEN
     SELECT model,source_model INTO old_model,old_source FROM public.products WHERE product_id=p_id;
     IF upper(p_model)=upper(old_model) THEN raw_model:=coalesce(nullif(old_source,''),old_model); END IF;
   END IF;
   -- Identity is the four red master columns, with whitespace removed from model.
   IF EXISTS (SELECT 1 FROM public.products z WHERE z.active AND (p_action='create' OR z.product_id<>p_id)
      AND public.c2_model_key(coalesce(nullif(z.source_model,''),z.model))=public.c2_model_key(raw_model)
      AND lower(trim(z.equipment_name))=lower(p_name) AND lower(trim(z.brand))=lower(p_brand)
      AND z.product_type=p_type) THEN RAISE EXCEPTION 'C2: Same equipment, product type, brand and supplier model already exist'; END IF;
   IF EXISTS (SELECT 1 FROM public.products z WHERE z.active AND (p_action='create' OR z.product_id<>p_id)
      AND public.c2_model_key(z.model)=public.c2_model_key(p_model)) THEN
     suffix:=trim(both '-' from regexp_replace(upper(normalize(p_name,NFKC)),'[^A-Z0-9]+','-','g'));
     IF suffix='' OR length(raw_model)+length(suffix)+1>100 THEN RAISE EXCEPTION 'C2: Duplicate model requires a shorter unique equipment suffix'; END IF;
     p_model:=raw_model||'-'||suffix;
     IF EXISTS (SELECT 1 FROM public.products z WHERE z.active AND (p_action='create' OR z.product_id<>p_id)
      AND public.c2_model_key(z.model)=public.c2_model_key(p_model)) THEN
       suffix:=suffix||'-'||trim(both '-' from regexp_replace(upper(normalize(p_brand,NFKC)),'[^A-Z0-9]+','-','g'))||'-'||upper(p_type);
       IF length(raw_model)+length(suffix)+1>100 THEN RAISE EXCEPTION 'C2: Duplicate model and equipment require a shorter unique brand suffix'; END IF;
       p_model:=raw_model||'-'||suffix;
     END IF;
     IF EXISTS (SELECT 1 FROM public.products z WHERE z.active AND (p_action='create' OR z.product_id<>p_id)
       AND public.c2_model_key(z.model)=public.c2_model_key(p_model)) THEN RAISE EXCEPTION 'C2: Model suffix still conflicts; review the product identity'; END IF;
   END IF;
   IF p_action='create' THEN
     base:=left(trim(both '-' from regexp_replace(upper(p_brand),'[^A-Z0-9]+','-','g')),20)||'-'||
           left(trim(both '-' from regexp_replace(upper(p_model),'[^A-Z0-9]+','-','g')),30);
     IF length(base)<3 THEN RAISE EXCEPTION 'C2: Brand and model require a usable identifier'; END IF;
     expanded:=base||'-'||left(trim(both '-' from regexp_replace(upper(p_name),'[^A-Z0-9]+','-','g')),25);
     ident:=base;
     WHILE EXISTS (SELECT 1 FROM public.products WHERE lower(product_id)=lower(ident)) LOOP
       n:=n+1; ident:=CASE WHEN n=2 THEN expanded ELSE expanded||'-'||n END;
       IF n>9999 THEN RAISE EXCEPTION 'C2: Product identifier unavailable'; END IF;
     END LOOP;
     INSERT INTO public.products(product_id,equipment_name,product_type,brand,model,size_capacity,
       created_at,last_edited_by,last_edited_at,last_change,source_model)
     VALUES(ident,p_name,p_type,p_brand,p_model,p_size,now(),actor,now(),'Created',raw_model);
   ELSE
     ident:=p_id;
     UPDATE public.products SET equipment_name=p_name,product_type=p_type,brand=p_brand,model=p_model,
       size_capacity=p_size,source_model=raw_model,row_version=row_version+1,last_edited_by=actor,last_edited_at=now(),
       last_change='Equipment, type or specifications' WHERE product_id=p_id;
   END IF;
 END IF;
 INSERT INTO public.audit_log(username,action,entity_type,entity_id)
 VALUES(actor,upper(p_action),'Product',ident);
 RETURN ident;
END
$fn$;
REVOKE ALL ON FUNCTION public.c2_product_write(text,text,text,bigint,text,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.c2_product_write(text,text,text,bigint,text,text,text,text,text) TO js_app_runtime;


CREATE OR REPLACE FUNCTION public.c2_company_master_batch(p_hash text,p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; r jsonb; ident text; existing public.products%ROWTYPE; n integer; added integer:=0; unchanged integer:=0; previews jsonb:='[]'::jsonb; canonical text; dt date;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 PERFORM public.c2_require_edit(actor,'Product Master');
 PERFORM public.c2_require_edit(actor,'Route: Bought Out');
 PERFORM public.c2_require_edit(actor,'Report');PERFORM public.c2_require_edit(actor,'Report: Product Master');
 IF jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 1000 OR octet_length(p_rows::text)>1000000 THEN RAISE EXCEPTION 'C2: Invalid company master batch'; END IF;
 LOCK TABLE public.products IN SHARE ROW EXCLUSIVE MODE;
 FOR r IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
   BEGIN
     IF jsonb_typeof(r) IS DISTINCT FROM 'object' OR coalesce(r->>'kind','') NOT IN ('STD','Spare','Other')
       OR length(trim(coalesce(r->>'name',''))) NOT BETWEEN 1 AND 200
       OR length(trim(coalesce(r->>'brand',''))) NOT BETWEEN 1 AND 100
       OR length(public.c2_model_key(coalesce(r->>'model',''))) NOT BETWEEN 1 AND 100
       OR length(coalesce(r->>'size',''))>200
       THEN RAISE EXCEPTION 'Required red-header field missing or invalid'; END IF;
     dt:=nullif(r->>'created','')::date;
     SELECT count(*) INTO n FROM public.products z WHERE z.active AND lower(trim(z.equipment_name))=lower(trim(r->>'name'))
       AND z.product_type=r->>'kind' AND lower(trim(z.brand))=lower(trim(r->>'brand'))
       AND public.c2_model_key(coalesce(nullif(z.source_model,''),z.model))=public.c2_model_key(r->>'model');
     IF n>1 THEN RAISE EXCEPTION 'Existing duplicate master identity; review manually'; END IF;
     IF n=1 THEN
       SELECT * INTO existing FROM public.products z WHERE z.active AND lower(trim(z.equipment_name))=lower(trim(r->>'name'))
         AND z.product_type=r->>'kind' AND lower(trim(z.brand))=lower(trim(r->>'brand'))
         AND public.c2_model_key(coalesce(nullif(z.source_model,''),z.model))=public.c2_model_key(r->>'model');
       IF coalesce(existing.size_capacity,'')<>coalesce(r->>'size','') THEN RAISE EXCEPTION 'Existing red-header identity has different size; use stable-ID edit workbook'; END IF;
       unchanged:=unchanged+1;ident:=existing.product_id;canonical:=existing.model;
     ELSE
       ident:=public.c2_product_write(p_hash,'create','',0,r->>'name',r->>'kind',r->>'brand',r->>'model',coalesce(r->>'size',''));
       IF dt IS NOT NULL THEN UPDATE public.products SET created_at=dt::timestamp AT TIME ZONE 'Asia/Kolkata' WHERE product_id=ident;END IF;
       SELECT model INTO canonical FROM public.products WHERE product_id=ident;
       added:=added+1;
     END IF;
     IF jsonb_array_length(previews)<200 THEN previews:=previews||jsonb_build_array(jsonb_build_object('row',r->>'row','equipment',r->>'name','supplierModel',r->>'model','model',canonical,'action',CASE WHEN n=1 THEN 'unchanged' ELSE 'create' END)); END IF;
   EXCEPTION WHEN OTHERS THEN RAISE EXCEPTION 'C2: Company master row %: %',r->>'row',SQLERRM;
   END;
 END LOOP;
 RETURN jsonb_build_object('ok',true,'added',added,'updated',0,'unchanged',unchanged,'errors','[]'::jsonb,'preview',previews);
END $fn$;
REVOKE ALL ON FUNCTION public.c2_company_master_batch(text,jsonb) FROM PUBLIC,js_app_runtime;
GRANT EXECUTE ON FUNCTION public.c2_company_master_batch(text,jsonb) TO js_app_runtime;

-- 017: read-only Fabrication master grouped on four red fields.
-- Run after 016 on the isolated test branch. No fabrication or stock records removed.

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
