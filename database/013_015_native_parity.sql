-- Run only on your isolated JS-App-Test-Branch after verifying 007–012.
-- One transaction; do not also run 013, 014, 015 individually.
BEGIN;
-- 013: Product Master report permission (after 007–012). Run on test branch as owner.

CREATE OR REPLACE FUNCTION public.c2_admin_write(p_hash text,p_action text,p_user text,p_password_hash text,
 p_permission text,p_level text,p_active boolean) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 PERFORM public.c2_require_edit(actor,'Superadmin');
 IF NOT EXISTS (SELECT 1 FROM public.app_users WHERE username=actor AND team='Admin') THEN
   RAISE EXCEPTION 'C2: Admin team required';
 END IF;
 IF p_user IS NULL OR p_user !~ '^[a-z0-9][a-z0-9._-]{1,79}$' OR p_user=actor THEN
   RAISE EXCEPTION 'C2: Invalid or protected username';
 END IF;
 IF p_action NOT IN ('create','reset','active','grant') THEN RAISE EXCEPTION 'C2: Invalid account operation'; END IF;
 IF p_action IN ('create','reset') AND (p_password_hash IS NULL OR p_password_hash !~ '^scrypt\$[A-Za-z0-9_-]{22}==\$[A-Za-z0-9_-]{86}==$') THEN
   RAISE EXCEPTION 'C2: Invalid generated password hash';
 END IF;
 IF p_action='create' THEN
   IF EXISTS (SELECT 1 FROM public.app_users WHERE username=p_user) THEN RAISE EXCEPTION 'C2: Username already exists'; END IF;
   INSERT INTO public.app_users(username,password_hash,active,team) VALUES(p_user,p_password_hash,true,'Operator');
 ELSE
   PERFORM 1 FROM public.app_users WHERE username=p_user AND coalesce(team,'')<>'Admin' FOR UPDATE;
   IF NOT FOUND OR EXISTS (SELECT 1 FROM public.user_access_matrix WHERE username=p_user AND permission='Superadmin' AND access_level<>'None') THEN
     RAISE EXCEPTION 'C2: Account missing or protected';
   END IF;
   IF p_action='reset' THEN
     UPDATE public.app_users SET password_hash=p_password_hash WHERE username=p_user;
   ELSIF p_action='active' THEN
     IF p_active IS NULL THEN RAISE EXCEPTION 'C2: Select account status'; END IF;
     UPDATE public.app_users SET active=p_active WHERE username=p_user;
   ELSE
     IF p_permission IS NULL OR p_permission NOT IN ('Dashboard','Product Master','Delete Products','Work Orders','Work Order Tracker','Stock In','Stock Out','Stock Book','Route: Bought Out','Route: Fabrication','Report','Report: Inventory Serial Detail','Report: Aging Analysis','Report: Warehouse Stock','Report: Free Stock','Report: Work Order Inventory','Report: Dispatch History','Report: Product Movement','Report: Purchase Analysis','Report: Margin Analysis','Report: Product Master','Pricing','Management Pricing Dashboard','Stock Purchase Cost')
        OR p_level IS NULL OR p_level NOT IN ('None','View','Edit') THEN RAISE EXCEPTION 'C2: Invalid permission'; END IF;
     INSERT INTO public.user_access_matrix(username,permission,access_level) VALUES(p_user,p_permission,p_level)
     ON CONFLICT(username,permission) DO UPDATE SET access_level=excluded.access_level;
   END IF;
   IF p_action IN ('reset','active') THEN
     DELETE FROM public.app_sessions WHERE username=p_user;
     DELETE FROM public.login_attempts WHERE username=p_user;
   END IF;
 END IF;
 INSERT INTO public.audit_log(username,action,entity_type,entity_id,details)
 VALUES(actor,'USER_'||upper(p_action),'Account',p_user,
 CASE WHEN p_action='grant' THEN jsonb_build_object('permission',p_permission,'level',p_level) ELSE '{}'::jsonb END);
 RETURN p_user;
END
$fn$;
REVOKE ALL ON FUNCTION public.c2_admin_write(text,text,text,text,text,text,boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.c2_admin_write(text,text,text,text,text,text,boolean) TO js_app_runtime;
-- Assign Report: Product Master explicitly in access matrix; no automatic grants.

-- 014: C2 receiving route correction and protected pricing. After 010–013 on isolated test branch.

SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='120s';
DO $guard$ BEGIN IF to_regprocedure('public.c2_receive_allocated(text,jsonb)') IS NULL OR to_regprocedure('public.c2_tracker_write(text,jsonb)') IS NULL THEN RAISE EXCEPTION 'Apply 010–013 first'; END IF; END $guard$;
CREATE OR REPLACE FUNCTION public.c2_receipt_candidates(p_hash text,p_number text,p_route text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; w public.work_orders%ROWTYPE; result jsonb;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 IF p_route IS NULL OR p_route <> 'Bought Out' THEN RAISE EXCEPTION 'C2: Invalid route'; END IF;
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
 IF route IS NULL OR route <> 'Bought Out' OR loc IS NULL OR loc NOT IN ('Bapu Nagar warehouse','Bakrol warehouse','Bapu Nagar showroom')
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


CREATE OR REPLACE FUNCTION public.c2_price_write(p_hash text,p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; w public.work_orders%ROWTYPE; l public.work_order_lines%ROWTYPE;
 old public.work_order_pricing%ROWTYPE; item jsonb; buy numeric; sell numeric; rev integer; changed integer:=0;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 PERFORM public.c2_require_edit(actor,'Pricing');
 IF jsonb_typeof(p_data->'items') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'C2: Select price rows'; END IF;
 IF jsonb_array_length(p_data->'items') NOT BETWEEN 1 AND 150 OR
 (SELECT count(DISTINCT j->>'id') FROM jsonb_array_elements(p_data->'items') j)<>jsonb_array_length(p_data->'items')
 THEN RAISE EXCEPTION 'C2: Select 1–150 distinct price rows'; END IF;
 SELECT * INTO w FROM public.work_orders WHERE active AND lower(trim(work_order_number))=lower(trim(p_data->>'number')) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Work Order not found'; END IF;
 PERFORM public.c2_lock_open_order(w.work_order_id);
 FOR item IN SELECT j FROM jsonb_array_elements(p_data->'items') j ORDER BY j->>'id' LOOP
   SELECT * INTO l FROM public.work_order_lines WHERE active AND work_order_id=w.work_order_id AND line_id=item->>'id' FOR UPDATE;
   IF NOT FOUND OR l.row_version::text IS DISTINCT FROM item->>'lineVersion' THEN RAISE EXCEPTION 'C2: Line changed; reload'; END IF;
   PERFORM public.c2_require_edit(actor,'Route: '||l.entry_type);
   SELECT * INTO old FROM public.work_order_pricing WHERE line_id=l.line_id FOR UPDATE;
   IF FOUND AND NOT old.active THEN RAISE EXCEPTION 'C2: Archived pricing requires administrator review'; END IF;
   rev:=coalesce(old.revision,0);
   IF rev::text IS DISTINCT FROM item->>'revision' THEN RAISE EXCEPTION 'C2: Pricing changed; reload'; END IF;
   buy:=nullif(item->>'purchase','')::numeric;sell:=nullif(item->>'selling','')::numeric;
   IF (buy IS NOT NULL AND (buy::text IN ('NaN','Infinity','-Infinity') OR buy<0 OR buy>10000000000 OR buy<>round(buy,2))) OR
      (sell IS NOT NULL AND (sell::text IN ('NaN','Infinity','-Infinity') OR sell<0 OR sell>10000000000 OR sell<>round(sell,2)))
   THEN RAISE EXCEPTION 'C2: Invalid price'; END IF;
   IF buy IS NULL AND sell IS NULL THEN CONTINUE; END IF;
   IF (buy IS NULL OR (old.purchase_unit_price=buy AND coalesce(old.purchase_set,true))) AND
      (sell IS NULL OR (old.selling_unit_price=sell AND coalesce(old.selling_set,true))) THEN CONTINUE; END IF;
   INSERT INTO public.work_order_pricing(line_id,pricing_id,purchase_unit_price,selling_unit_price,purchase_set,selling_set,revision,updated_at,updated_by,last_change,active)
   VALUES(l.line_id,'PRC-'||gen_random_uuid()::text,buy,sell,buy IS NOT NULL,sell IS NOT NULL,1,now(),actor,'Pricing saved',true)
   ON CONFLICT(line_id) DO UPDATE SET
      purchase_unit_price=coalesce(EXCLUDED.purchase_unit_price,work_order_pricing.purchase_unit_price),
      selling_unit_price=coalesce(EXCLUDED.selling_unit_price,work_order_pricing.selling_unit_price),
      purchase_set=CASE WHEN EXCLUDED.purchase_set THEN true ELSE work_order_pricing.purchase_set END,
      selling_set=CASE WHEN EXCLUDED.selling_set THEN true ELSE work_order_pricing.selling_set END,
      revision=rev+1,row_version=work_order_pricing.row_version+1,updated_at=now(),updated_by=actor,last_change='Pricing updated';
   INSERT INTO public.audit_log(username,action,entity_type,entity_id,details) VALUES(actor,'PRICING_UPDATED','WorkOrderPricing',l.line_id,jsonb_build_object('purchaseChanged',buy IS NOT NULL,'sellingChanged',sell IS NOT NULL,'revision',rev+1));
   changed:=changed+1;
 END LOOP;
 RETURN jsonb_build_object('ok',true,'changed',changed);
END $fn$;
REVOKE ALL ON FUNCTION public.c2_price_write(text,jsonb) FROM PUBLIC,js_app_runtime;
GRANT EXECUTE ON FUNCTION public.c2_price_write(text,jsonb) TO js_app_runtime;


-- 015: Current saved Work Order revisions and fabrication duplicate review.
-- Isolated test branch, after migrations 007–014.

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
