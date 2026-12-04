-- 015: Current saved Work Order revisions and fabrication duplicate review.
-- Isolated test branch, after migrations 007–014.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='120s';
DO $guard$ BEGIN IF to_regprocedure('public.c2_price_write(text,jsonb)') IS NULL THEN RAISE EXCEPTION 'Apply 014 first'; END IF; END $guard$;
CREATE OR REPLACE FUNCTION public.c2_revision_locked(p_order text,p_line text,p_product text,p_fab text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $fn$
 SELECT EXISTS(SELECT 1 FROM public.stock_receipts r WHERE r.active AND r.work_order_id=p_order AND
 (r.work_order_line_id=p_line OR (r.work_order_line_id IS NULL AND ((p_product IS NOT NULL AND r.product_id=p_product) OR (p_fab IS NOT NULL AND r.fabrication_id=p_fab)))))
$fn$;
REVOKE ALL ON FUNCTION public.c2_revision_locked(text,text,text,text) FROM PUBLIC,js_app_runtime;
CREATE OR REPLACE FUNCTION public.c2_revision_read(p_hash text,p_number text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; w public.work_orders%ROWTYPE; rows jsonb; snap jsonb;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 IF (SELECT count(*) FROM public.user_access_matrix WHERE username=actor AND permission IN ('Work Orders','Route: Bought Out','Route: Fabrication') AND access_level IN ('View','Edit'))<>3
 THEN RAISE EXCEPTION 'C2: Work Orders and both material routes required'; END IF;
 SELECT * INTO w FROM public.work_orders WHERE active AND lower(trim(work_order_number))=lower(trim(p_number));
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Work Order not found'; END IF;
 SELECT snapshot_json INTO snap FROM public.work_order_versions WHERE work_order_id=w.work_order_id AND version=w.current_version AND withdrawn_at IS NULL;
 IF snap IS NULL THEN RAISE EXCEPTION 'C2: Legacy order needs an initial reconciled snapshot'; END IF;
 IF (SELECT count(*) FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id)>130 THEN RAISE EXCEPTION 'C2: Too many items'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('lineId',l.line_id,'productId',coalesce(l.product_id,l.fabrication_id),'entryType',l.entry_type,
 'code',coalesce(l.code,''),'description',l.equipment_name,'size',coalesce(l.size_capacity,''),'qty',l.planned_qty,'model',l.model,'brand',l.brand,
 'section',coalesce(l.section,''),'itemRemarks',coalesce(l.item_remarks,''),'itemDescription',coalesce(l.item_description,''),
 'lineVersion',l.row_version::text,'receiptLocked',public.c2_revision_locked(w.work_order_id,l.line_id,l.product_id,l.fabrication_id))
 ORDER BY coalesce((SELECT min(ord) FROM jsonb_array_elements(snap->'items') WITH ORDINALITY x(i,ord) WHERE i->>'lineId'=l.line_id),999999),l.line_id),'[]'::jsonb)
 INTO rows FROM public.work_order_lines l WHERE l.active AND l.work_order_id=w.work_order_id;
 RETURN jsonb_build_object('id',w.work_order_id,'version',w.current_version,'status',w.status,
 'meta',jsonb_build_object('workOrderNumber',w.work_order_number,'workOrderType',w.order_type,'workOrderDate',w.creation_date,'deliveryDate',w.promise_date,'salesPerson',w.sales_person,
 'specs',coalesce(w.specs,''),'structure',coalesce(w.structure,''),'gasFitting',coalesce(w.gas_fitting,''),'quoteReference',coalesce(w.quote_reference,''),'checkedBy',coalesce(w.checked_by,'')),
 'items',rows);
END $fn$;
CREATE OR REPLACE FUNCTION public.c2_revise_wo(p_hash text,p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; w public.work_orders%ROWTYPE; l public.work_order_lines%ROWTYPE; master public.products%ROWTYPE; m jsonb; item jsonb; prior jsonb;
 lines jsonb:='[]'::jsonb; snapshot jsonb; ids text[]:=ARRAY[]::text[]; ident text; route text; prod text; fab text; catalog text; catalog_key text; cat text;
 name text; brand_name text; model_name text; size_name text; code_name text; phase_name text; remarks text; description text;
 qty integer; version_next integer; start_day date; end_day date; k text; v text; lim integer; existed boolean; diff boolean; locked boolean; changed_count integer:=0;
 colors text[]:=ARRAY['#8763bc','#197b91','#b56d26','#b34469','#327b50','#5f6bac','#975183'];
BEGIN
 actor:=public.c2_session_actor(p_hash);
 PERFORM public.c2_require_edit(actor,'Work Orders');
 PERFORM public.c2_require_edit(actor,'Route: Bought Out');PERFORM public.c2_require_edit(actor,'Route: Fabrication');
 IF jsonb_typeof(p_data->'meta') IS DISTINCT FROM 'object' OR jsonb_typeof(p_data->'items') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'C2: Invalid revision draft'; END IF;
 IF jsonb_array_length(p_data->'items') NOT BETWEEN 1 AND 130 OR octet_length(p_data::text)>1000000 THEN RAISE EXCEPTION 'C2: Invalid draft size'; END IF;
 m:=p_data->'meta';
 -- Serialize catalog resolution with existing V1/product writes; do not change identity constraints.
 LOCK TABLE public.products,public.fabrication_catalog IN SHARE ROW EXCLUSIVE MODE;
 SELECT * INTO w FROM public.work_orders WHERE active AND lower(trim(work_order_number))=lower(trim(m->>'workOrderNumber')) FOR UPDATE;
 IF NOT FOUND OR w.current_version IS NULL OR w.current_version::text IS DISTINCT FROM p_data->>'version' THEN RAISE EXCEPTION 'C2: Saved version changed; reload'; END IF;
 IF w.work_order_number IS DISTINCT FROM m->>'workOrderNumber' THEN RAISE EXCEPTION 'C2: Work Order number is immutable'; END IF;
 PERFORM public.c2_lock_open_order(w.work_order_id);
 SELECT snapshot_json INTO prior FROM public.work_order_versions WHERE work_order_id=w.work_order_id AND version=w.current_version AND withdrawn_at IS NULL;
 IF prior IS NULL THEN RAISE EXCEPTION 'C2: Current snapshot missing'; END IF;
 IF coalesce(m->>'workOrderType','') NOT IN ('Project','Retail','Other') OR length(trim(coalesce(m->>'quoteReference',''))) NOT BETWEEN 1 AND 120 OR coalesce(m->>'workOrderDate','') !~ '^\d{4}-\d{2}-\d{2}$' THEN RAISE EXCEPTION 'C2: Invalid Work Order header'; END IF;
 start_day:=(m->>'workOrderDate')::date;
 end_day:=nullif(m->>'deliveryDate','')::date;
 IF end_day<start_day THEN RAISE EXCEPTION 'C2: Delivery date precedes Work Order date'; END IF;
 FOR k,lim IN SELECT * FROM (VALUES ('salesPerson',120),('specs',100),('structure',180),('gasFitting',100),('quoteReference',120),('checkedBy',140)) AS limits(field,maximum) LOOP
   v:=coalesce(m->>k,'');IF length(v)>lim OR v~'^[=+@]' THEN RAISE EXCEPTION 'C2: Invalid header field'; END IF;
 END LOOP;
 -- First process every included line. Missing current rows are archived only after locks are checked.
 FOR item IN SELECT value FROM jsonb_array_elements(p_data->'items') LOOP
   IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'C2: Invalid item'; END IF;
   route:=coalesce(item->>'entryType','');
   IF route NOT IN ('Bought Out','Fabrication') OR coalesce(item->>'qty','') !~ '^\d{1,10}$' THEN RAISE EXCEPTION 'C2: Invalid route or quantity'; END IF;
   IF (item->>'qty')::numeric>2147483647 THEN RAISE EXCEPTION 'C2: Quantity too large'; END IF;
   qty:=(item->>'qty')::integer;
   FOR k,lim IN SELECT * FROM (VALUES ('code',100),('description',1800),('size',200),('model',150),('brand',150),('section',120),('itemRemarks',600),('itemDescription',1800),('productId',100),('lineId',150)) AS limits(field,maximum) LOOP
     v:=coalesce(item->>k,'');IF length(v)>lim OR v~'^[=+@]' THEN RAISE EXCEPTION 'C2: Invalid item field'; END IF;
   END LOOP;
   name:=trim(coalesce(item->>'description',''));brand_name:=trim(coalesce(item->>'brand',''));model_name:=trim(coalesce(item->>'model',''));size_name:=trim(coalesce(item->>'size',''));
   code_name:=trim(coalesce(item->>'code',''));phase_name:=trim(coalesce(item->>'section',''));remarks:=trim(coalesce(item->>'itemRemarks',''));description:=trim(coalesce(item->>'itemDescription',''));
   ident:=nullif(trim(item->>'lineId'),'');existed:=ident IS NOT NULL;
   prod:=NULL;fab:=NULL;catalog:=NULL;cat:='Other';locked:=false;diff:=true;
   IF existed THEN
     IF ident=ANY(ids) THEN RAISE EXCEPTION 'C2: Duplicate line ID'; END IF;
     SELECT * INTO l FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id AND line_id=ident FOR UPDATE;
     IF NOT FOUND OR l.row_version::text IS DISTINCT FROM item->>'lineVersion' THEN RAISE EXCEPTION 'C2: Item changed or is not part of this order'; END IF;
     IF l.entry_type<>route THEN RAISE EXCEPTION 'C2: Route changes require removing an unreceived row and adding a new row; historical route keys stay intact'; END IF;
     locked:=public.c2_revision_locked(w.work_order_id,ident,l.product_id,l.fabrication_id);
     prod:=l.product_id;fab:=l.fabrication_id;catalog:=l.fabrication_catalog_id;cat:=coalesce(l.product_type,'Other');
     diff:=ROW(name,brand_name,model_name,size_name,qty,code_name,phase_name,remarks,description) IS DISTINCT FROM
       ROW(l.equipment_name,l.brand,l.model,coalesce(l.size_capacity,''),l.planned_qty,coalesce(l.code,''),coalesce(l.section,''),coalesce(l.item_remarks,''),coalesce(l.item_description,''));
     IF nullif(item->>'productId','') IS NOT NULL AND item->>'productId' IS DISTINCT FROM coalesce(prod,fab) THEN diff:=true; END IF;
     IF locked AND diff THEN RAISE EXCEPTION 'C2: Received product is locked: %',l.equipment_name; END IF;
   ELSE ident:='WOL-'||replace(gen_random_uuid()::text,'-','');END IF;
   IF NOT existed OR diff THEN
     IF route='Bought Out' THEN
       SELECT * INTO master FROM public.products p WHERE p.active AND upper(regexp_replace(normalize(trim(p.model),NFKC),'\s+','','g'))=upper(regexp_replace(normalize(trim(model_name),NFKC),'\s+','','g'));
       IF NOT FOUND OR (SELECT count(*) FROM public.products p WHERE p.active AND upper(regexp_replace(normalize(trim(p.model),NFKC),'\s+','','g'))=upper(regexp_replace(normalize(trim(model_name),NFKC),'\s+','','g')))<>1
         OR name<>master.equipment_name OR brand_name<>master.brand OR model_name<>master.model OR (nullif(item->>'productId','') IS NOT NULL AND item->>'productId'<>master.product_id)
       THEN RAISE EXCEPTION 'C2: Select exact unique active master name, model and brand for %',name; END IF;
       prod:=master.product_id;cat:=master.product_type;size_name:=coalesce(nullif(size_name,''),master.size_capacity);fab:=NULL;catalog:=NULL;
     ELSE
       IF name='' OR (nullif(item->>'productId','') IS NOT NULL AND item->>'productId' IS DISTINCT FROM fab) THEN RAISE EXCEPTION 'C2: Invalid custom fabrication identity'; END IF;
       fab:=coalesce(fab,'FAB-'||replace(gen_random_uuid()::text,'-',''));prod:=NULL;
       catalog_key:=public.c2_catalog_key_part(name)||'|'||public.c2_catalog_key_part(brand_name)||'|'||public.c2_catalog_key_part(model_name)||'|'||public.c2_catalog_key_part(size_name);
       SELECT catalog_id INTO catalog FROM public.fabrication_catalog WHERE active AND normalized_key=catalog_key;
       IF catalog IS NULL THEN catalog:='FCT-'||replace(gen_random_uuid()::text,'-','');INSERT INTO public.fabrication_catalog(catalog_id,normalized_key,equipment_name,brand,model,size_capacity,category,last_used_at) VALUES(catalog,catalog_key,name,brand_name,model_name,size_name,cat,now()); END IF;
     END IF;
     IF existed THEN
       UPDATE public.work_order_lines SET product_id=prod,fabrication_id=fab,equipment_name=name,brand=brand_name,model=model_name,size_capacity=size_name,planned_qty=qty,code=code_name,section=phase_name,item_remarks=remarks,item_description=description,product_type=cat,category=cat,fabrication_catalog_id=catalog,last_edited_by=actor,last_edited_at=now(),last_change='Work Order Studio: Revised item',row_version=row_version+1 WHERE line_id=ident;
     ELSE
       INSERT INTO public.work_order_lines(line_id,work_order_id,product_id,fabrication_id,equipment_name,model,brand,entry_type,planned_qty,created_at,size_capacity,product_type,code,section,category,fabrication_catalog_id,item_remarks,item_description,last_edited_by,last_edited_at,last_change)
       VALUES(ident,w.work_order_id,prod,fab,name,model_name,brand_name,route,qty,now(),size_name,cat,code_name,phase_name,cat,catalog,remarks,description,actor,now(),'Work Order Studio: New item');
     END IF;
     IF route='Fabrication' THEN
       IF existed THEN
         UPDATE public.fabrication_products SET equipment_name=name,brand=brand_name,model=model_name,size_capacity=size_name,product_type=cat,catalog_id=catalog,last_edited_by=actor,last_edited_at=now(),row_version=row_version+1 WHERE fabrication_id=fab AND work_order_line_id=ident AND active;
         IF NOT FOUND THEN RAISE EXCEPTION 'C2: Fabrication master missing'; END IF;
       ELSE INSERT INTO public.fabrication_products(fabrication_id,work_order_id,work_order_line_id,equipment_name,brand,model,size_capacity,product_type,created_at,catalog_id,last_edited_by,last_edited_at)
         VALUES(fab,w.work_order_id,ident,name,brand_name,model_name,size_name,cat,now(),catalog,actor,now());
       END IF;
     END IF;
     changed_count:=changed_count+1;
   END IF;
   ids:=array_append(ids,ident);
   lines:=lines||jsonb_build_array(jsonb_build_object('lineId',ident,'productId',coalesce(prod,fab),'catalogId',coalesce(catalog,''),'entryType',route,'code',code_name,'description',name,'size',size_name,'qty',qty,'model',model_name,'brand',brand_name,'section',phase_name,'itemRemarks',remarks,'itemDescription',description,'category',cat));
 END LOOP;
 FOR l IN SELECT * FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id AND NOT(line_id=ANY(ids)) ORDER BY line_id FOR UPDATE LOOP
   IF public.c2_revision_locked(w.work_order_id,l.line_id,l.product_id,l.fabrication_id) THEN RAISE EXCEPTION 'C2: Cannot remove received product %',l.equipment_name; END IF;
   UPDATE public.work_order_lines SET active=false,row_version=row_version+1,last_edited_by=actor,last_edited_at=now(),last_change='Work Order Studio: Removed from current version' WHERE line_id=l.line_id;
   UPDATE public.fabrication_products SET active=false,row_version=row_version+1,last_edited_by=actor,last_edited_at=now() WHERE work_order_line_id=l.line_id AND active;
   changed_count:=changed_count+1;
 END LOOP;
 SELECT coalesce(max(version),0)+1 INTO version_next FROM public.work_order_versions WHERE work_order_id=w.work_order_id;
 snapshot:=prior||jsonb_build_object('workOrderNumber',w.work_order_number,'workOrderType',m->>'workOrderType','workOrderDate',start_day,'deliveryDate',end_day,'salesPerson',coalesce(m->>'salesPerson',''),'preparedBy',actor,'checkedBy',coalesce(m->>'checkedBy',''),'specs',coalesce(m->>'specs',''),'structure',coalesce(m->>'structure',''),'gasFitting',coalesce(m->>'gasFitting',''),'quoteReference',trim(m->>'quoteReference'),'items',lines);
 INSERT INTO public.work_order_versions(version_id,work_order_id,version,snapshot_json,saved_at,saved_by,change_summary,accent_color)
 VALUES('WOV-'||replace(gen_random_uuid()::text,'-',''),w.work_order_id,version_next,snapshot,now(),actor,'Work Order Studio: Revised ('||changed_count||' item changes)',colors[1+(version_next-1)%7]);
 UPDATE public.work_orders SET order_type=m->>'workOrderType',creation_date=start_day,promise_date=end_day,sales_person=coalesce(m->>'salesPerson',''),specs=coalesce(m->>'specs',''),structure=coalesce(m->>'structure',''),gas_fitting=coalesce(m->>'gasFitting',''),quote_reference=trim(m->>'quoteReference'),checked_by=coalesce(m->>'checkedBy',''),prepared_by=actor,current_version=version_next,last_edited_by=actor,last_edited_at=now(),last_change='Work Order Studio: Revision '||version_next,row_version=row_version+1 WHERE work_order_id=w.work_order_id;
 INSERT INTO public.audit_log(username,action,entity_type,entity_id,details) VALUES(actor,'REVISE','WorkOrder',w.work_order_id,jsonb_build_object('version',version_next,'changedItems',changed_count));
 RETURN jsonb_build_object('ok',true,'version',version_next,'changed',changed_count,'message','Work Order saved as Version '||version_next||'.');
END $fn$;
CREATE OR REPLACE FUNCTION public.c2_fabrication_review(p_hash text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; findings jsonb;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 IF (SELECT count(*) FROM public.user_access_matrix WHERE username=actor AND permission IN ('Work Orders','Route: Fabrication') AND access_level IN ('View','Edit'))<>2 THEN RAISE EXCEPTION 'C2: Fabrication review access required'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(q)),'[]'::jsonb) INTO findings FROM (
 SELECT w.work_order_number AS "Work Order",f.work_order_line_id AS "Line ID",f.fabrication_id AS "Fabrication ID",
 CASE WHEN NOT l.active THEN 'ORPHAN — inactive line' WHEN l.fabrication_id IS DISTINCT FROM f.fabrication_id THEN 'REVIEW — inconsistent master' ELSE 'REVIEW — duplicate active ownership' END AS "Status",
 EXISTS(SELECT 1 FROM public.stock_receipts r WHERE r.active AND (r.fabrication_id=f.fabrication_id OR r.work_order_line_id=f.work_order_line_id)) AS "Referenced by stock"
 FROM public.fabrication_products f JOIN public.work_orders w USING(work_order_id) JOIN public.work_order_lines l ON l.line_id=f.work_order_line_id
 WHERE f.active AND (NOT l.active OR l.fabrication_id IS DISTINCT FROM f.fabrication_id OR (SELECT count(*) FROM public.fabrication_products z WHERE z.active AND z.work_order_line_id=f.work_order_line_id)>1)
 ORDER BY w.work_order_number,f.work_order_line_id LIMIT 250) q;
 RETURN findings;
END $fn$;
REVOKE ALL ON FUNCTION public.c2_revision_read(text,text),public.c2_revise_wo(text,jsonb),public.c2_fabrication_review(text) FROM PUBLIC,js_app_runtime;
GRANT EXECUTE ON FUNCTION public.c2_revision_read(text,text),public.c2_revise_wo(text,jsonb),public.c2_fabrication_review(text) TO js_app_runtime;
COMMIT;
