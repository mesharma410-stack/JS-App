-- 013: Product Master report permission (after 007–012). Run on test branch as owner.
BEGIN;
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
COMMIT;
