-- 012: Work Order-linked Stock In, batch receipts. Isolated test branch only.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='120s';
DO $guard$
BEGIN
 IF to_regprocedure('public.c2_dispatch_write(text,jsonb)') IS NULL THEN RAISE EXCEPTION 'Apply 010 and 011 first'; END IF;
END $guard$;

CREATE OR REPLACE FUNCTION public.c2_receipt_candidates(p_hash text,p_number text,p_route text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; w public.work_orders%ROWTYPE; result jsonb;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 IF p_route IS NULL OR p_route NOT IN ('Bought Out','Fabrication') THEN RAISE EXCEPTION 'C2: Invalid route'; END IF;
 PERFORM 1 FROM public.user_access_matrix WHERE username=actor AND permission='Stock In' AND access_level IN ('View','Edit') FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Stock In access required'; END IF;
 PERFORM 1 FROM public.user_access_matrix WHERE username=actor AND permission='Route: '||p_route AND access_level IN ('View','Edit') FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Route access required'; END IF;
 SELECT * INTO w FROM public.work_orders WHERE active AND lower(trim(work_order_number))=lower(trim(p_number));
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Work Order not found'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id AND entry_type=p_route) THEN RAISE EXCEPTION 'C2: No accessible lines'; END IF;
 IF (SELECT count(*) FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id AND entry_type=p_route)>130 THEN RAISE EXCEPTION 'C2: Too many lines'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',l.line_id,'product',l.equipment_name,'model',l.model,'brand',l.brand,'size',l.size_capacity,'phase',l.section,'planned',l.planned_qty,
 'received',coalesce(r.qty,0),'remaining',greatest(0,l.planned_qty-coalesce(r.qty,0)),'version',l.row_version::text) ORDER BY l.line_id),'[]'::jsonb) INTO result
 FROM public.work_order_lines l
 LEFT JOIN LATERAL (SELECT sum(sr.declared_qty) qty FROM public.stock_receipts sr WHERE sr.active AND sr.work_order_line_id=l.line_id) r ON true
 WHERE l.active AND l.work_order_id=w.work_order_id AND l.entry_type=p_route;
 RETURN jsonb_build_object('number',w.work_order_number,'status',w.status,'route',p_route,'lines',result);
END $fn$;

CREATE OR REPLACE FUNCTION public.c2_receive_allocated(p_hash text,p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; w public.work_orders%ROWTYPE; l public.work_order_lines%ROWTYPE; route text; loc text; day date; item jsonb;
 serials text[]; s text; cost numeric; qty integer; received bigint; receipt_id text; receipt_ids text[]:=ARRAY[]::text[];
 total integer:=0; note_text text; vendor text;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 PERFORM public.c2_require_edit(actor,'Stock In');
 route:=p_data->>'route';loc:=p_data->>'location';day:=(p_data->>'date')::date;
 IF route IS NULL OR route NOT IN ('Bought Out','Fabrication') OR loc IS NULL OR loc NOT IN ('Bapu Nagar warehouse','Bakrol warehouse','Bapu Nagar showroom')
 OR day IS NULL OR day>(now() AT TIME ZONE 'Asia/Kolkata')::date THEN RAISE EXCEPTION 'C2: Invalid route, location or date'; END IF;
 PERFORM public.c2_require_edit(actor,'Route: '||route);
 IF jsonb_typeof(p_data->'items') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'C2: Select receipt lines'; END IF;
 IF jsonb_array_length(p_data->'items') NOT BETWEEN 1 AND 60 OR (SELECT count(DISTINCT j->>'id') FROM jsonb_array_elements(p_data->'items') j)<>jsonb_array_length(p_data->'items')
 THEN RAISE EXCEPTION 'C2: Select 1 to 60 distinct product lines'; END IF;
 SELECT * INTO w FROM public.work_orders WHERE active AND lower(trim(work_order_number))=lower(trim(p_data->>'number')) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Work Order not found'; END IF;
 PERFORM public.c2_lock_open_order(w.work_order_id);
 FOR item IN SELECT j FROM jsonb_array_elements(p_data->'items') j ORDER BY j->>'id' LOOP
   SELECT * INTO l FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id AND entry_type=route AND line_id=item->>'id' FOR UPDATE;
   IF NOT FOUND OR l.row_version::text IS DISTINCT FROM item->>'version' THEN RAISE EXCEPTION 'C2: Work Order line changed; reload'; END IF;
   IF route='Bought Out' THEN
     PERFORM 1 FROM public.products WHERE active AND product_id=l.product_id FOR SHARE;
   ELSE
     PERFORM 1 FROM public.fabrication_products WHERE active AND fabrication_id=l.fabrication_id AND work_order_line_id=l.line_id FOR SHARE;
   END IF;
   IF NOT FOUND THEN RAISE EXCEPTION 'C2: Product master missing or inactive'; END IF;
   IF EXISTS(SELECT 1 FROM public.stock_receipts r WHERE r.active AND r.work_order_line_id=l.line_id AND
       (r.entry_type IS DISTINCT FROM route OR r.work_order_id IS DISTINCT FROM w.work_order_id OR r.product_id IS DISTINCT FROM l.product_id OR r.fabrication_id IS DISTINCT FROM l.fabrication_id
       OR r.declared_qty IS DISTINCT FROM (SELECT count(*)::integer FROM public.stock_units u WHERE u.active AND u.stock_in_id=r.stock_in_id)))
   THEN RAISE EXCEPTION 'C2: Inconsistent existing receipt; correct it before receiving'; END IF;
   -- Legacy allocated receipt without a line cannot safely be assigned to a repeated product.
   IF EXISTS(SELECT 1 FROM public.stock_receipts r WHERE r.active AND r.work_order_id=w.work_order_id AND r.work_order_line_id IS NULL
        AND ((route='Bought Out' AND r.product_id=l.product_id) OR (route='Fabrication' AND r.fabrication_id=l.fabrication_id)))
   THEN RAISE EXCEPTION 'C2: Legacy receipt requires line reconciliation'; END IF;
   SELECT coalesce(sum(declared_qty),0) INTO received FROM public.stock_receipts WHERE active AND work_order_line_id=l.line_id;
   qty:=(item->>'qty')::integer;
   IF qty IS NULL OR qty NOT BETWEEN 1 AND 500 OR qty>l.planned_qty-received OR total+qty>2000 THEN RAISE EXCEPTION 'C2: Quantity exceeds remaining or batch limit'; END IF;
   IF jsonb_typeof(item->'serials') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'C2: Enter serial numbers'; END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(item->'serials') j WHERE jsonb_typeof(j)<>'string') THEN RAISE EXCEPTION 'C2: Invalid serial'; END IF;
   SELECT array_agg(trim(v)) INTO serials FROM jsonb_array_elements_text(item->'serials') v;
   IF coalesce(cardinality(serials),0)<>qty OR EXISTS(SELECT 1 FROM unnest(serials) x WHERE length(x) NOT BETWEEN 1 AND 100)
    OR (SELECT count(DISTINCT lower(x)) FROM unnest(serials) x)<>qty THEN RAISE EXCEPTION 'C2: Enter one unique serial per unit'; END IF;
   cost:=(item->>'cost')::numeric;
   IF cost IS NULL OR cost::text IN ('NaN','Infinity','-Infinity') OR cost<0 OR cost>10000000000 OR cost<>round(cost,2) THEN RAISE EXCEPTION 'C2: Invalid cost'; END IF;
   note_text:=trim(coalesce(item->>'remarks',''));vendor:=trim(coalesce(item->>'vendor',''));
   IF length(note_text)>600 OR length(vendor)>140 THEN RAISE EXCEPTION 'C2: Remarks or vendor too long'; END IF;
   receipt_id:='SIN-'||gen_random_uuid()::text;
   INSERT INTO public.stock_receipts(stock_in_id,entry_type,product_id,fabrication_id,work_order_line_id,work_order_id,purchase_date,receipt_location,product_type,equipment_name,brand,model,size_capacity,declared_qty,unit_cost,cost_provided,created_at,last_edited_by,last_edited_at,last_change,remarks,vendor_name)
   VALUES(receipt_id,route,l.product_id,l.fabrication_id,l.line_id,w.work_order_id,day,loc,l.product_type,l.equipment_name,l.brand,l.model,l.size_capacity,qty,cost,(route='Bought Out' OR cost>0),now(),actor,now(),'Received '||qty||' unit(s)',note_text,vendor);
   FOREACH s IN ARRAY serials LOOP
     INSERT INTO public.stock_units(unit_id,serial,stock_in_id,location,work_order_id) VALUES('UNIT-'||gen_random_uuid()::text,s,receipt_id,loc,w.work_order_id);
   END LOOP;
   total:=total+qty;receipt_ids:=array_append(receipt_ids,receipt_id);
   INSERT INTO public.audit_log(username,action,entity_type,entity_id,details) VALUES(actor,'CREATE','StockIn',receipt_id,jsonb_build_object('lineId',l.line_id,'qty',qty,'workOrder',w.work_order_number,'route',route));
 END LOOP;
 RETURN jsonb_build_object('ok',true,'units',total,'ids',to_jsonb(receipt_ids));
END $fn$;
REVOKE ALL ON FUNCTION public.c2_receipt_candidates(text,text,text),public.c2_receive_allocated(text,jsonb) FROM PUBLIC,js_app_runtime;
GRANT EXECUTE ON FUNCTION public.c2_receipt_candidates(text,text,text),public.c2_receive_allocated(text,jsonb) TO js_app_runtime;
COMMIT;
