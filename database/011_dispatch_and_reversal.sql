-- 011: Native Stock Out creation and reversal. Isolated test branch only.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='120s';
DO $guard$
BEGIN
 IF to_regprocedure('public.c2_tracker_write(text,jsonb)') IS NULL THEN RAISE EXCEPTION 'Apply migration 010 first'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.c2_dispatch_candidates(p_hash text,p_number text,p_location text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; w public.work_orders%ROWTYPE; allowed text[]; units jsonb;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 PERFORM 1 FROM public.user_access_matrix WHERE username=actor AND permission='Stock Out' AND access_level IN ('View','Edit') FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Stock Out access required'; END IF;
 IF p_location IS NULL OR p_location NOT IN ('Bapu Nagar warehouse','Bakrol warehouse','Bapu Nagar showroom') THEN RAISE EXCEPTION 'C2: Choose a warehouse'; END IF;
 PERFORM 1 FROM public.user_access_matrix WHERE username=actor AND permission IN ('Route: Bought Out','Route: Fabrication') FOR SHARE;
 SELECT array_agg(substring(permission from 8)) INTO allowed FROM public.user_access_matrix
 WHERE username=actor AND permission IN ('Route: Bought Out','Route: Fabrication') AND access_level IN ('View','Edit');
 IF allowed IS NULL THEN RAISE EXCEPTION 'C2: Route access required'; END IF;
 SELECT * INTO w FROM public.work_orders WHERE active AND lower(trim(work_order_number))=lower(trim(p_number));
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM public.work_order_lines l WHERE l.active AND l.work_order_id=w.work_order_id AND l.entry_type=ANY(allowed))
 THEN RAISE EXCEPTION 'C2: Work Order not found or no accessible lines'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.serial),'[]'::jsonb) INTO units
 FROM (SELECT u.serial, r.entry_type AS route,coalesce(r.equipment_name,p.equipment_name,'') AS equipment,coalesce(r.model,p.model,'') AS model
 FROM public.stock_units u JOIN public.stock_receipts r ON r.stock_in_id=u.stock_in_id
 LEFT JOIN public.products p ON p.product_id=r.product_id
 WHERE u.active AND r.active AND u.work_order_id=w.work_order_id AND u.location=p_location AND r.entry_type=ANY(allowed)
 AND NOT EXISTS(SELECT 1 FROM public.dispatch_units du JOIN public.dispatches d ON d.stock_out_id=du.stock_out_id WHERE du.unit_id=u.unit_id AND du.active AND d.active)
 ORDER BY u.serial LIMIT 501) q;
 IF jsonb_array_length(units)>500 THEN RAISE EXCEPTION 'C2: More than 500 available units; contact administrator'; END IF;
 RETURN jsonb_build_object('number',w.work_order_number,'status',w.status,'location',p_location,'units',units);
END $fn$;

CREATE OR REPLACE FUNCTION public.c2_dispatch_write(p_hash text,p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $fn$
DECLARE actor text; action_name text; w public.work_orders%ROWTYPE; d public.dispatches%ROWTYPE;
 order_id text; loc text; mode_name text; day date; selected text[]; unit_ids text[]; route text; ident text; count_units integer;
BEGIN
 actor:=public.c2_session_actor(p_hash);
 PERFORM public.c2_require_edit(actor,'Stock Out');
 action_name:=p_data->>'action';
 IF action_name='reverse' THEN
   SELECT work_order_id INTO order_id FROM public.dispatches WHERE stock_out_id=p_data->>'id' AND active;
   IF NOT FOUND OR order_id IS NULL THEN RAISE EXCEPTION 'C2: Dispatch not found or already reversed'; END IF;
   SELECT * INTO w FROM public.work_orders WHERE work_order_id=order_id FOR UPDATE;
   PERFORM public.c2_lock_open_order(order_id);
   SELECT * INTO d FROM public.dispatches WHERE stock_out_id=p_data->>'id' AND active FOR UPDATE;
   IF NOT FOUND OR d.work_order_id IS DISTINCT FROM order_id OR d.row_version::text IS DISTINCT FROM p_data->>'version'
   THEN RAISE EXCEPTION 'C2: Dispatch changed; reload'; END IF;
   FOR route IN SELECT DISTINCT r.entry_type FROM public.dispatch_units du JOIN public.stock_units u ON u.unit_id=du.unit_id JOIN public.stock_receipts r ON r.stock_in_id=u.stock_in_id WHERE du.active AND du.stock_out_id=d.stock_out_id ORDER BY r.entry_type LOOP
     PERFORM public.c2_require_edit(actor,'Route: '||route);
   END LOOP;
   IF NOT EXISTS(SELECT 1 FROM public.dispatch_units WHERE active AND stock_out_id=d.stock_out_id) THEN RAISE EXCEPTION 'C2: Dispatch has no active units'; END IF;
   IF EXISTS(SELECT 1 FROM public.dispatch_units du JOIN public.stock_units u ON u.unit_id=du.unit_id JOIN public.stock_receipts r ON r.stock_in_id=u.stock_in_id WHERE du.active AND du.stock_out_id=d.stock_out_id AND (NOT u.active OR NOT r.active OR u.work_order_id IS DISTINCT FROM order_id OR u.location IS DISTINCT FROM d.location))
   THEN RAISE EXCEPTION 'C2: Inconsistent dispatch history; contact administrator'; END IF;
   UPDATE public.dispatch_units SET active=false WHERE stock_out_id=d.stock_out_id AND active;
   GET DIAGNOSTICS count_units=ROW_COUNT;
   UPDATE public.dispatches SET active=false,row_version=row_version+1,last_edited_by=actor,last_edited_at=now(),last_change='Reversed' WHERE stock_out_id=d.stock_out_id;
   INSERT INTO public.audit_log(username,action,entity_type,entity_id,details) VALUES(actor,'REVERSE','StockOut',d.stock_out_id,jsonb_build_object('qty',count_units,'workOrder',w.work_order_number));
   RETURN jsonb_build_object('ok',true,'id',d.stock_out_id,'qty',count_units);
 END IF;
 IF action_name IS DISTINCT FROM 'create' THEN RAISE EXCEPTION 'C2: Invalid dispatch action'; END IF;
 loc:=p_data->>'location';mode_name:=p_data->>'mode';day:=(p_data->>'date')::date;
 IF loc IS NULL OR loc NOT IN ('Bapu Nagar warehouse','Bakrol warehouse','Bapu Nagar showroom') OR mode_name IS NULL OR mode_name NOT IN ('Partial','Complete') OR day IS NULL OR day>(now() AT TIME ZONE 'Asia/Kolkata')::date THEN RAISE EXCEPTION 'C2: Invalid dispatch details'; END IF;
 SELECT * INTO w FROM public.work_orders WHERE active AND lower(trim(work_order_number))=lower(trim(p_data->>'number')) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'C2: Work Order not found'; END IF;
 PERFORM public.c2_lock_open_order(w.work_order_id);
 IF EXISTS(SELECT 1 FROM public.stock_receipts r WHERE r.active AND r.work_order_id=w.work_order_id AND r.receipt_location=loc
 AND (r.declared_qty IS DISTINCT FROM (SELECT count(*)::integer FROM public.stock_units u WHERE u.active AND u.stock_in_id=r.stock_in_id)
 OR EXISTS(SELECT 1 FROM public.stock_units u WHERE u.active AND u.stock_in_id=r.stock_in_id AND (u.location IS DISTINCT FROM loc OR u.work_order_id IS DISTINCT FROM w.work_order_id))))
 THEN RAISE EXCEPTION 'C2: Dispatch blocked by inconsistent receipt; correct it first'; END IF;
 IF mode_name='Partial' THEN
   IF jsonb_typeof(p_data->'serials') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'C2: Select serials'; END IF;
   IF jsonb_array_length(p_data->'serials') NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'C2: Select 1 to 500 serials'; END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_data->'serials') j WHERE jsonb_typeof(j)<>'string') THEN RAISE EXCEPTION 'C2: Invalid serial'; END IF;
   SELECT array_agg(lower(trim(v))) INTO selected FROM jsonb_array_elements_text(p_data->'serials') v;
   IF EXISTS(SELECT 1 FROM unnest(selected) s WHERE length(s) NOT BETWEEN 1 AND 100) OR (SELECT count(DISTINCT s) FROM unnest(selected) s)<>cardinality(selected) THEN RAISE EXCEPTION 'C2: Duplicate or invalid serials'; END IF;
 END IF;
 -- No route filter here: Complete means every available unit, not just visible units.
 -- Each selected route must be editable below before any writes.
 SELECT array_agg(q.unit_id) INTO unit_ids FROM (
 SELECT u.unit_id FROM public.stock_units u JOIN public.stock_receipts r ON r.stock_in_id=u.stock_in_id
 WHERE u.active AND r.active AND u.work_order_id=w.work_order_id AND u.location=loc
 AND r.work_order_id=w.work_order_id AND r.receipt_location=loc
 AND NOT EXISTS(SELECT 1 FROM public.dispatch_units du JOIN public.dispatches dd ON dd.stock_out_id=du.stock_out_id WHERE du.unit_id=u.unit_id AND du.active AND dd.active)
 AND (mode_name='Complete' OR lower(trim(u.serial))=ANY(selected)) ORDER BY u.unit_id LIMIT 501 FOR UPDATE OF u) q;
 count_units:=coalesce(cardinality(unit_ids),0);
 IF count_units NOT BETWEEN 1 AND 500 OR (mode_name='Partial' AND count_units<>cardinality(selected)) THEN RAISE EXCEPTION 'C2: Some serials unavailable or batch limit exceeded; reload'; END IF;
 -- Complete mode must match the exact set the browser confirmed (no silent additions).
 IF mode_name='Complete' THEN
   IF jsonb_typeof(p_data->'serials') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'serials')<>count_units THEN RAISE EXCEPTION 'C2: Complete selection changed or contains inaccessible units; reload'; END IF;
   IF EXISTS(SELECT 1 FROM public.stock_units u WHERE u.unit_id=ANY(unit_ids) AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements_text(p_data->'serials') s WHERE lower(trim(s))=lower(trim(u.serial)))) THEN RAISE EXCEPTION 'C2: Complete selection changed; reload'; END IF;
 END IF;
 FOR route IN SELECT DISTINCT r.entry_type FROM public.stock_units u JOIN public.stock_receipts r ON r.stock_in_id=u.stock_in_id WHERE u.unit_id=ANY(unit_ids) ORDER BY r.entry_type LOOP
   PERFORM public.c2_require_edit(actor,'Route: '||route);
 END LOOP;
 ident:='SOUT-'||gen_random_uuid()::text;
 INSERT INTO public.dispatches(stock_out_id,work_order_id,location,dispatch_date,dispatch_mode,created_at,last_edited_by,last_edited_at,last_change)
 VALUES(ident,w.work_order_id,loc,day,mode_name,now(),actor,now(),'Dispatched '||count_units||' unit(s)');
 INSERT INTO public.dispatch_units(stock_out_id,unit_id) SELECT ident,u FROM unnest(unit_ids) u;
 INSERT INTO public.audit_log(username,action,entity_type,entity_id,details) VALUES(actor,'CREATE','StockOut',ident,jsonb_build_object('qty',count_units,'workOrder',w.work_order_number,'mode',mode_name));
 RETURN jsonb_build_object('ok',true,'id',ident,'qty',count_units);
END $fn$;
REVOKE ALL ON FUNCTION public.c2_dispatch_candidates(text,text,text),public.c2_dispatch_write(text,jsonb) FROM PUBLIC,js_app_runtime;
GRANT EXECUTE ON FUNCTION public.c2_dispatch_candidates(text,text,text),public.c2_dispatch_write(text,jsonb) TO js_app_runtime;
COMMIT;
