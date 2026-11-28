-- 010: Native C2 tracker and serialized fabrication packing. TEST BRANCH ONLY.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='120s';
DO $guard$
BEGIN
 IF to_regprocedure('public.c2_lock_open_order(text)') IS NULL
 OR to_regprocedure('public.c2_session_actor(text)') IS NULL
 OR to_regprocedure('public.c2_save_new_wo(text,jsonb)') IS NULL
 OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='stock_receipts' AND column_name='fabrication_id')
 THEN RAISE EXCEPTION 'Apply and verify migrations 007, 008, 009 in order first'; END IF;
END $guard$;
-- Same route sequence as original Final 10C2. Do not overwrite configured rows.
INSERT INTO public.work_order_stage_definitions(track_type,stage,sort_order,is_final)
SELECT route,stage,n::integer,n=array_length(stages,1)
FROM (VALUES
 ('Bought Out',ARRAY['Not Started','Purchase Requested','Purchase Order Placed','Supplier Confirmed','In Transit','Received','Quality Check','Ready to Dispatch','Completed']),
 ('Fabrication',ARRAY['In Gate','Cutting','Bending','Assembly','Welding','Butting','Testing','Finishing','Packing','Dispatch'])
) s(route,stages) CROSS JOIN LATERAL unnest(stages) WITH ORDINALITY u(stage,n)
ON CONFLICT(track_type,stage) DO NOTHING;

CREATE OR REPLACE FUNCTION public.c2_tracker_read(p_hash text,p_number text,p_route text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; w public.work_orders%ROWTYPE; lines jsonb; stages jsonb;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 IF p_route IS NULL OR p_route NOT IN ('Bought Out','Fabrication') THEN RAISE EXCEPTION 'C2: Invalid route'; END IF;
 PERFORM 1 FROM public.user_access_matrix WHERE username=actor AND permission='Work Order Tracker' AND access_level IN ('View','Edit') FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Tracker access required'; END IF;
 PERFORM 1 FROM public.user_access_matrix WHERE username=actor AND permission='Route: '||p_route AND access_level IN ('View','Edit') FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Route access required'; END IF;
 SELECT * INTO w FROM public.work_orders WHERE active AND lower(trim(work_order_number))=lower(trim(p_number));
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Work Order not found'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id AND entry_type=p_route) THEN
 RAISE EXCEPTION 'C2: No accessible lines for that route'; END IF;
 IF (SELECT count(*) FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id AND entry_type=p_route)>130 THEN RAISE EXCEPTION 'C2: Too many lines; contact administrator'; END IF;
 SELECT coalesce(jsonb_agg(stage ORDER BY sort_order,stage),'[]'::jsonb) INTO stages FROM public.work_order_stage_definitions WHERE active AND track_type=p_route;
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'id',l.line_id,'product',l.equipment_name,'model',l.model,'phase',l.section,'qty',l.planned_qty,
 'stage',coalesce(t.stage,CASE WHEN p_route='Fabrication' THEN 'In Gate' ELSE 'Not Started' END),
 'updatedBy',t.updated_by,'updatedAt',t.updated_at,'note',t.note,
 'received',coalesce(r.qty,0),'remaining',greatest(0,l.planned_qty-coalesce(r.qty,0)),
 'stamp',l.row_version::text||':'||coalesce(t.stage_id,'')
 ) ORDER BY l.line_id),'[]'::jsonb) INTO lines
 FROM public.work_order_lines l
 LEFT JOIN LATERAL (SELECT * FROM public.work_order_tracker z WHERE z.active AND z.work_order_line_id=l.line_id ORDER BY z.updated_at DESC,z.stage_id DESC LIMIT 1) t ON true
 LEFT JOIN LATERAL (SELECT sum(sr.declared_qty) qty FROM public.stock_receipts sr WHERE sr.active AND sr.work_order_line_id=l.line_id) r ON true
 WHERE l.active AND l.work_order_id=w.work_order_id AND l.entry_type=p_route;
 RETURN jsonb_build_object('number',w.work_order_number,'status',w.status,'route',p_route,'stages',stages,'lines',lines,'version',w.current_version);
END $fn$;

CREATE OR REPLACE FUNCTION public.c2_tracker_write(p_hash text,p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; w public.work_orders%ROWTYPE; l public.work_order_lines%ROWTYPE;
 item jsonb; route text; stage_name text; note_text text; location_name text; receipt_day date;
 prior text; prior_stage text; expected text; received bigint; remaining integer;
 serials text[]; serial text; cost numeric; receipt_id text; changed integer:=0; total_units integer:=0;
 packing boolean; stage_ident text; team_name text;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 PERFORM public.c2_require_edit(actor,'Work Order Tracker');
 route:=p_data->>'route';stage_name:=p_data->>'stage';note_text:=trim(coalesce(p_data->>'note',''));
 IF route IS NULL OR route NOT IN ('Bought Out','Fabrication') OR length(note_text)>300 THEN RAISE EXCEPTION 'C2: Invalid route or note'; END IF;
 PERFORM public.c2_require_edit(actor,'Route: '||route);
 IF NOT EXISTS(SELECT 1 FROM public.work_order_stage_definitions WHERE active AND track_type=route AND stage=stage_name)
 THEN RAISE EXCEPTION 'C2: Select an active stage'; END IF;
 IF jsonb_typeof(p_data->'items') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'C2: Select product lines'; END IF;
 IF jsonb_array_length(p_data->'items') NOT BETWEEN 1 AND 130 THEN RAISE EXCEPTION 'C2: Select 1 to 130 product lines'; END IF;
 IF (SELECT count(DISTINCT x->>'id') FROM jsonb_array_elements(p_data->'items') x)<>jsonb_array_length(p_data->'items')
 THEN RAISE EXCEPTION 'C2: Duplicate or missing line ID'; END IF;
 -- One order lock serializes stage and packing against Hold/Cancel approval and other tracker writes.
 SELECT * INTO w FROM public.work_orders WHERE active AND lower(trim(work_order_number))=lower(trim(p_data->>'number')) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Work Order not found'; END IF;
 PERFORM public.c2_lock_open_order(w.work_order_id);
 packing:=route='Fabrication' AND stage_name='Packing';
 IF packing THEN
   PERFORM public.c2_require_edit(actor,'Stock In');
   IF jsonb_array_length(p_data->'items')>60 THEN RAISE EXCEPTION 'C2: Maximum 60 packing rows'; END IF;
   location_name:=p_data->>'location';
   IF location_name IS NULL OR location_name NOT IN ('Bapu Nagar warehouse','Bakrol warehouse','Bapu Nagar showroom') THEN RAISE EXCEPTION 'C2: Choose a warehouse'; END IF;
   receipt_day:=(p_data->>'date')::date;
   IF receipt_day IS NULL OR receipt_day> (now() AT TIME ZONE 'Asia/Kolkata')::date THEN RAISE EXCEPTION 'C2: Invalid receipt date'; END IF;
   SELECT team INTO team_name FROM public.app_users WHERE username=actor;
 END IF;
 FOR item IN SELECT x FROM jsonb_array_elements(p_data->'items') x ORDER BY x->>'id' LOOP
   SELECT * INTO l FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id AND entry_type=route AND line_id=item->>'id' FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'C2: Selected line no longer belongs to this work order and route'; END IF;
   SELECT stage_id,stage INTO prior,prior_stage FROM public.work_order_tracker WHERE active AND work_order_line_id=l.line_id ORDER BY updated_at DESC,stage_id DESC LIMIT 1;
   expected:=l.row_version::text||':'||coalesce(prior,'');
   IF item->>'stamp' IS DISTINCT FROM expected THEN RAISE EXCEPTION 'C2: Work Order or tracker changed. Reload and review'; END IF;
   IF packing OR (route='Fabrication' AND stage_name='Dispatch') THEN
     IF EXISTS(SELECT 1 FROM public.stock_receipts r WHERE r.active AND r.work_order_line_id=l.line_id
       AND (r.entry_type<>'Fabrication' OR r.work_order_id IS DISTINCT FROM w.work_order_id OR r.fabrication_id IS DISTINCT FROM l.fabrication_id
       OR r.declared_qty IS DISTINCT FROM (SELECT count(*)::integer FROM public.stock_units u WHERE u.active AND u.stock_in_id=r.stock_in_id)))
     THEN RAISE EXCEPTION 'C2: Inconsistent fabrication receipt; correct it first'; END IF;
     SELECT coalesce(sum(declared_qty),0) INTO received FROM public.stock_receipts WHERE active AND work_order_line_id=l.line_id;
     IF route='Fabrication' AND stage_name='Dispatch' AND (coalesce(prior_stage,'') NOT IN ('Packing','Dispatch') OR received<l.planned_qty) THEN
       RAISE EXCEPTION 'C2: Complete Packing (Serial Add) before Dispatch'; END IF;
   END IF;
   IF packing THEN
     remaining:=l.planned_qty-received;
     IF remaining NOT BETWEEN 1 AND 500 OR total_units+remaining>2000 THEN RAISE EXCEPTION 'C2: No remaining units or batch exceeds safe limit'; END IF;
     IF jsonb_typeof(item->'serials') IS DISTINCT FROM 'array' OR jsonb_typeof(item->'cost') NOT IN ('string','number') THEN RAISE EXCEPTION 'C2: Enter serials and fabrication cost'; END IF;
     IF EXISTS(SELECT 1 FROM jsonb_array_elements(item->'serials') v WHERE jsonb_typeof(v)<>'string') THEN RAISE EXCEPTION 'C2: Invalid serial'; END IF;
     SELECT array_agg(trim(v)) INTO serials FROM jsonb_array_elements_text(item->'serials') v;
     IF coalesce(cardinality(serials),0)<>remaining OR EXISTS(SELECT 1 FROM unnest(serials) s WHERE length(s) NOT BETWEEN 1 AND 100)
       OR (SELECT count(DISTINCT lower(s)) FROM unnest(serials) s)<>remaining THEN RAISE EXCEPTION 'C2: Enter exactly the remaining number of distinct serials'; END IF;
     cost:=(item->>'cost')::numeric;
     IF cost IS NULL OR cost::text IN ('NaN','Infinity','-Infinity') OR cost<0 OR cost>10000000000 OR cost<>round(cost,2) THEN RAISE EXCEPTION 'C2: Invalid fabrication cost'; END IF;
     IF cost>0 AND coalesce(team_name,'') !~* '\mppc\M' THEN
       PERFORM 1 FROM public.user_access_matrix WHERE username=actor AND permission='Management Pricing Dashboard' AND access_level IN ('View','Edit') FOR SHARE;
       IF NOT FOUND THEN RAISE EXCEPTION 'C2: Only PPC or authorized management may enter nonzero fabrication cost'; END IF;
     END IF;
     receipt_id:='SIN-'||gen_random_uuid()::text;
     INSERT INTO public.stock_receipts(stock_in_id,entry_type,product_id,fabrication_id,work_order_line_id,work_order_id,purchase_date,receipt_location,product_type,equipment_name,brand,model,size_capacity,declared_qty,unit_cost,cost_provided,created_at,last_edited_by,last_edited_at)
     VALUES(receipt_id,route,NULL,l.fabrication_id,l.line_id,w.work_order_id,receipt_day,location_name,l.product_type,l.equipment_name,l.brand,l.model,l.size_capacity,remaining,cost,true,now(),actor,now());
     FOREACH serial IN ARRAY serials LOOP
       INSERT INTO public.stock_units(unit_id,serial,stock_in_id,location,work_order_id) VALUES('UNIT-'||gen_random_uuid()::text,serial,receipt_id,location_name,w.work_order_id);
     END LOOP;
     total_units:=total_units+remaining;
     note_text:='Packing serials completed to '||location_name;
     INSERT INTO public.audit_log(username,action,entity_type,entity_id,details) VALUES(actor,'FABRICATION_PACKING_STOCKIN','StockIn',receipt_id,jsonb_build_object('workOrder',w.work_order_number,'lineId',l.line_id,'qty',remaining));
   END IF;
   -- Keep a historical inactive stage row rather than overwrite it.
   UPDATE public.work_order_tracker SET active=false WHERE active AND work_order_line_id=l.line_id;
   stage_ident:='STG-'||gen_random_uuid()::text;
   INSERT INTO public.work_order_tracker(stage_id,work_order_id,work_order_line_id,entry_type,stage,updated_at,updated_by,note)
   VALUES(stage_ident,w.work_order_id,l.line_id,route,stage_name,clock_timestamp(),actor,note_text);
   INSERT INTO public.audit_log(username,action,entity_type,entity_id,details)
   VALUES(actor,'TRACKER_STAGE','WorkOrder',w.work_order_id,jsonb_build_object('lineId',l.line_id,'stage',stage_name,'route',route));
   changed:=changed+1;
 END LOOP;
 RETURN jsonb_build_object('ok',true,'changed',changed,'units',total_units);
END $fn$;
REVOKE ALL ON FUNCTION public.c2_tracker_read(text,text,text),public.c2_tracker_write(text,jsonb) FROM PUBLIC,js_app_runtime;
GRANT EXECUTE ON FUNCTION public.c2_tracker_read(text,text,text),public.c2_tracker_write(text,jsonb) TO js_app_runtime;
COMMIT;
