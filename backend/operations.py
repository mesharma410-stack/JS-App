"""Quantity-only filtered stock, dashboard and order choice APIs."""
from datetime import date,datetime
from zoneinfo import ZoneInfo
from .c2_read import allowed_routes,LOCATIONS
from .auth import can,digest

def filters(q):
    f={}
    for k in ('q','location','equipment','model','brand','workOrder','productType','route','allocation','from','to','scope','after','period','dispatchFrom','dispatchTo'):
        v=q.get(k,'')
        if not isinstance(v,str) or len(v)>(1000 if k=='after' else 150):raise ValueError('Invalid filter')
        f[k]=v.strip()
    for k in ('from','to','dispatchFrom','dispatchTo'):
        if f[k]:date.fromisoformat(f[k])
    if f['from'] and f['to'] and f['from']>f['to']:raise ValueError('Invalid receipt date range')
    if f['dispatchFrom'] and f['dispatchTo'] and f['dispatchFrom']>f['dispatchTo']:raise ValueError('Invalid dispatch date range')
    if f['allocation'] not in ('','Free','Engaged') or f['scope'] not in ('','physical','free','engaged','critical'):raise ValueError('Invalid allocation')
    if f['period'] not in ('','day','week','month','year'):raise ValueError('Invalid period')
    return f
BASE="""WITH stock AS (
 SELECT u.unit_id id,u.serial,u.location,r.stock_in_id,r.entry_type route,
 coalesce(r.equipment_name,p.equipment_name,'') equipment,coalesce(r.model,p.model,'') model,
 coalesce(r.brand,p.brand,'') brand,coalesce(r.product_type,p.product_type,'') product_type,
 coalesce(r.size_capacity,p.size_capacity,'') size,coalesce(w.work_order_number,'') wo,coalesce(w.status,'') status,
 r.purchase_date received,greatest(0,%s::date-r.purchase_date) age,
 CASE WHEN u.work_order_id IS NULL THEN 'Free' ELSE 'Engaged' END allocation
 FROM stock_units u JOIN stock_receipts r USING(stock_in_id)
 LEFT JOIN products p ON p.product_id=r.product_id LEFT JOIN work_orders w ON w.work_order_id=u.work_order_id
 WHERE u.active AND r.active AND r.entry_type=ANY(%s)
 AND NOT EXISTS (SELECT 1 FROM dispatch_units du JOIN dispatches d USING(stock_out_id)
 WHERE du.unit_id=u.unit_id AND du.active AND d.active)
 ), filtered AS (SELECT * FROM stock WHERE true"""
def scoped(grants,page,q):
    routes=allowed_routes(grants,page); f=filters(q);args=[datetime.now(ZoneInfo('Asia/Kolkata')).date(),routes]; sql=BASE
    for k,col in [('location','location'),('equipment','equipment'),('model','model'),('brand','brand'),('workOrder','wo'),('productType','product_type'),('route','route'),('allocation','allocation')]:
        if f[k]:sql+=' AND lower('+col+')=lower(%s)';args.append(f[k])
    if f['q']:sql+=" AND strpos(lower(concat_ws(' ',serial,stock_in_id,equipment,model,brand,wo,location,route)),lower(%s))>0";args.append(f['q'])
    for k,op in [('from','>='),('to','<=')]:
        if f[k]:sql+=' AND received '+op+' %s::date';args.append(f[k])
    if f['scope'] in ('free','critical'):sql+=" AND allocation='Free'"
    if f['scope']=='engaged':sql+=" AND allocation='Engaged'"
    if f['scope']=='critical':sql+=" AND age>90"
    return sql+') ',args,f,routes
def inventory(cur,grants,page,q):
    sql,args,f,routes=scoped(grants,page,{**dict(q),'scope':''})
    detail_sql,detail_args,_,_=scoped(grants,page,q)
    cur.execute(sql+"""SELECT count(*) physical,count(*) FILTER(WHERE allocation='Free') free,
       count(*) FILTER(WHERE allocation='Engaged') engaged,count(*) FILTER(WHERE allocation='Free' AND age>90) critical FROM filtered""",args); counts=cur.fetchone()
    cur.execute(detail_sql+"""SELECT id,serial AS "Serial",location AS "Location",route AS "Entry type",equipment AS "Equipment",product_type AS "Product type",brand AS "Brand",model AS "Model",size AS "Size",wo AS "Work Order",status AS "WO Status",received AS "Received",age AS "Age days",allocation AS "Allocation",stock_in_id AS "Stock In ID" FROM filtered WHERE id>%s ORDER BY id LIMIT 51""",[*detail_args,f['after']]);rows=cur.fetchall()
    result={'counts':counts,'rows':rows[:50],'next':rows[49]['id'] if len(rows)>50 else None}
    if q.get('group')=='1':
        cur.execute(detail_sql+'''SELECT jsonb_build_array(location,route,equipment,brand,model)::text AS id,location AS "Location",route AS "Entry type",equipment AS "Equipment",brand AS "Brand",model AS "Model",count(*) AS "On hand",count(*) FILTER(WHERE allocation='Free') AS "Free",count(*) FILTER(WHERE allocation='Engaged') AS "Engaged",count(*) FILTER(WHERE allocation='Free' AND age>90) AS "Critical free" FROM filtered WHERE jsonb_build_array(location,route,equipment,brand,model)::text>%s GROUP BY 1,2,3,4,5,6 ORDER BY 1 LIMIT 51''',[*detail_args,f['after']]);groups=cur.fetchall()
        result.update(rows=groups[:50],next=groups[49]['id'] if len(groups)>50 else None)
    if q.get('summary')=='1':
        def fetch(key,query,extra=()):
            cur.execute(sql+query,[*args,*extra]);result[key]=cur.fetchall()
        fetch('locations',"""SELECT location AS "Location",count(*) FILTER(WHERE allocation='Free') AS "Free",count(*) FILTER(WHERE allocation='Engaged') AS "Engaged" FROM filtered GROUP BY location ORDER BY location""")
        fetch('aging',"""SELECT CASE WHEN age<=60 THEN '0–60 days' WHEN age<=90 THEN '61–90 days' WHEN age<=150 THEN '91–150 days' WHEN age<=210 THEN '151–210 days' ELSE '211+ days' END AS "Age",count(*) FILTER(WHERE allocation='Free') AS "Free",count(*) FILTER(WHERE allocation='Engaged') AS "Engaged" FROM filtered GROUP BY 1 ORDER BY min(age)""")
        fetch('timeline',"""SELECT date_trunc(%s,received::timestamp)::date AS "Period",count(*) FILTER(WHERE allocation='Free') AS "Free",count(*) FILTER(WHERE allocation='Engaged') AS "Engaged" FROM filtered GROUP BY 1 ORDER BY 1 DESC LIMIT 60""",(f['period'] or 'month',))
        fetch('oldest',"""SELECT equipment AS "Equipment",model AS "Model",location AS "Location",count(*) AS "Units",max(age) AS "Oldest days" FROM filtered WHERE allocation='Free' GROUP BY 1,2,3 ORDER BY 5 DESC LIMIT 20""")
        fetch('equipment',"""SELECT equipment AS "Equipment",count(*) AS "Units" FROM filtered WHERE allocation='Free' GROUP BY 1 ORDER BY 2 DESC,1 LIMIT 20""")
        fetch('engaged',"""SELECT wo AS "Work Order",equipment AS "Equipment",count(*) AS "Units" FROM filtered WHERE allocation='Engaged' GROUP BY 1,2 ORDER BY 3 DESC LIMIT 30""")
        result['recent']=recent_dispatch(cur,grants,page,q)['rows']
        if can(grants,'Work Order Tracker'):
            tracker_routes=allowed_routes(grants,'Work Order Tracker')
            cur.execute("""SELECT l.entry_type AS "Route",coalesce(t.stage,CASE WHEN l.entry_type='Fabrication' THEN 'In Gate' ELSE 'Not Started' END) AS "Stage",count(*) AS "Lines",sum(l.planned_qty) AS "Units"
            FROM work_order_lines l JOIN work_orders w USING(work_order_id)
            LEFT JOIN LATERAL(SELECT stage FROM work_order_tracker t WHERE t.active AND t.work_order_line_id=l.line_id ORDER BY updated_at DESC,stage_id DESC LIMIT 1)t ON true
            WHERE l.active AND w.active AND l.entry_type=ANY(%s) GROUP BY 1,2 ORDER BY 1,2""",(tracker_routes,));result['tracker']=cur.fetchall()
    return result

def choices(cur,grants,mode,q):
    page={'receipt':'Stock In','dispatch':'Stock Out','tracker':'Work Order Tracker','pricing':'Pricing','workorder':'Work Orders'}[mode]
    routes=allowed_routes(grants,page); f=filters(q)
    if mode=='receipt':
        if 'Bought Out' not in routes:return []
        condition="""EXISTS(SELECT 1 FROM work_order_lines l WHERE l.active AND l.work_order_id=w.work_order_id AND l.entry_type='Bought Out' AND l.planned_qty>coalesce((SELECT sum(r.declared_qty) FROM stock_receipts r WHERE r.active AND r.work_order_line_id=l.line_id),0))"""
        args=[]
    elif mode=='dispatch':
        condition="""EXISTS(SELECT 1 FROM stock_units u JOIN stock_receipts r USING(stock_in_id) WHERE u.active AND r.active AND u.work_order_id=w.work_order_id AND r.entry_type=ANY(%s) AND (%s='' OR u.location=%s) AND NOT EXISTS(SELECT 1 FROM dispatch_units du JOIN dispatches d USING(stock_out_id) WHERE du.unit_id=u.unit_id AND du.active AND d.active))"""
        args=[routes,f['location'],f['location']]
    else:
        condition="""EXISTS(SELECT 1 FROM work_order_lines l WHERE l.active AND l.work_order_id=w.work_order_id AND l.entry_type=ANY(%s))""";args=[routes]
    cur.execute("SELECT w.work_order_number AS number,w.status FROM work_orders w WHERE w.active AND "+condition+" AND strpos(lower(w.work_order_number),lower(%s))>0 "+(" AND lower(trim(w.status)) NOT IN ('hold','held','cancel','cancelled','canceled')" if mode!='tracker' else "")+" ORDER BY w.creation_date DESC,w.work_order_number LIMIT 100",[*args,f['q']])
    return cur.fetchall()


def product_insights(cur,grants):
    if 'Bought Out' not in allowed_routes(grants,'Product Master'):
        raise PermissionError('ACCESS_DENIED: Bought Out route required')
    sql="""WITH movement AS (
    SELECT r.product_id,u.work_order_id, r.purchase_date,
      EXISTS(SELECT 1 FROM dispatch_units du JOIN dispatches d USING(stock_out_id) WHERE du.active AND d.active AND du.unit_id=u.unit_id) dispatched
    FROM stock_units u JOIN stock_receipts r USING(stock_in_id)
    WHERE u.active AND r.active AND r.entry_type='Bought Out'
    ), stats AS (
    SELECT p.product_id,p.equipment_name,p.model,
    count(m.product_id) received,count(m.product_id) FILTER(WHERE m.dispatched) dispatched,
    count(m.product_id) FILTER(WHERE NOT m.dispatched) onhand,
    count(m.product_id) FILTER(WHERE NOT m.dispatched AND m.work_order_id IS NULL) free,
    count(m.product_id) FILTER(WHERE NOT m.dispatched AND m.work_order_id IS NOT NULL) engaged,
    count(m.product_id) FILTER(WHERE NOT m.dispatched AND m.work_order_id IS NULL AND %s::date-m.purchase_date>90) critical
    FROM products p LEFT JOIN movement m ON m.product_id=p.product_id WHERE p.active GROUP BY 1,2,3) """
    args=[datetime.now(ZoneInfo('Asia/Kolkata')).date()]
    cur.execute(sql+'SELECT count(*) products,coalesce(sum(received),0) received,coalesce(sum(dispatched),0) dispatched,coalesce(sum(onhand),0) onhand,coalesce(sum(free),0) free,coalesce(sum(engaged),0) engaged,coalesce(sum(critical),0) critical FROM stats',args)
    result={'totals':cur.fetchone()}
    for key in ('dispatched','critical'):
        cur.execute(sql+'SELECT equipment_name AS "Equipment",model AS "Model",'+key+' AS "Units" FROM stats WHERE '+key+'>0 ORDER BY '+key+' DESC,product_id LIMIT 15',args)
        result[key]=cur.fetchall()
    return result


def filter_values(cur,grants,page,field,q):
    columns={'equipment':'equipment','model':'model','brand':'brand','workOrder':'wo'}
    if field not in columns or not isinstance(q,str) or len(q)>150:raise ValueError('Invalid suggestion filter')
    if page=='Product Master':
        if 'Bought Out' not in allowed_routes(grants,page):raise PermissionError('ACCESS_DENIED: Bought Out')
        col={'equipment':'equipment_name','model':'model','brand':'brand'}.get(field)
        if not col:raise ValueError('Unsupported product filter')
        cur.execute('SELECT DISTINCT '+col+' AS value FROM products WHERE active AND '+col+"<>'' AND strpos(lower("+col+"),lower(%s))>0 ORDER BY 1 LIMIT 60",(q,))
    elif page in ('Dashboard','Stock Book'):
        sql,args,_,_=scoped(grants,page,{})
        col=columns[field]
        cur.execute(sql+'SELECT DISTINCT '+col+' AS value FROM filtered WHERE '+col+"<>'' AND strpos(lower("+col+"),lower(%s))>0 ORDER BY 1 LIMIT 60",[*args,q])
    else:raise ValueError('Invalid suggestion page')
    return [r['value'] for r in cur.fetchall()]


def recent_dispatch(cur,grants,page,q,export=False):
    routes=allowed_routes(grants,page); f=filters(q)
    sql="""SELECT d.dispatch_date AS "Dispatch date",d.stock_out_id AS "Dispatch ID",
        u.unit_id AS id,coalesce(w.work_order_number,'') AS "Work Order",coalesce(w.status,'') AS "WO Status",
        coalesce(r.equipment_name,p.equipment_name,'') AS "Equipment",coalesce(r.model,p.model,'') AS "Model",
        u.serial AS "Serial",d.location AS "Location",r.entry_type AS "Route",d.dispatch_mode AS "Mode"
        FROM dispatches d JOIN dispatch_units du USING(stock_out_id) JOIN stock_units u USING(unit_id)
        JOIN stock_receipts r USING(stock_in_id) LEFT JOIN products p ON p.product_id=r.product_id
        LEFT JOIN work_orders w ON w.work_order_id=d.work_order_id
        WHERE d.active AND du.active AND r.active AND u.active AND r.entry_type=ANY(%s)"""
    args=[routes]
    for k,col in [('location','d.location'),('equipment','coalesce(r.equipment_name,p.equipment_name,\'\')'),('model','coalesce(r.model,p.model,\'\')'),
                  ('brand','coalesce(r.brand,p.brand,\'\')'),('workOrder','w.work_order_number'),('productType','coalesce(r.product_type,p.product_type,\'\')'),('route','r.entry_type')]:
        if f[k]:sql+=' AND lower('+col+')=lower(%s)';args.append(f[k])
    if f['q']:
        sql+=" AND strpos(lower(concat_ws(' ',u.serial,d.stock_out_id,w.work_order_number,r.equipment_name,r.model,r.brand,d.location)),lower(%s))>0";args.append(f['q'])
    for k,op in [('dispatchFrom','>='),('dispatchTo','<=')]:
        if f[k]:sql+=' AND d.dispatch_date '+op+' %s::date';args.append(f[k])
    if f['allocation']=='Free':sql+=' AND d.work_order_id IS NULL'
    if f['allocation']=='Engaged':sql+=' AND d.work_order_id IS NOT NULL'
    if not export and q.get('dispatchAfter'):
        cursor=q['dispatchAfter']
        if not isinstance(cursor,str) or len(cursor)>500:raise ValueError('Invalid history cursor')
        try:day,ident,uid=cursor.split('|',2);date.fromisoformat(day)
        except ValueError:raise ValueError('Invalid history cursor')
        sql+=' AND (d.dispatch_date,d.stock_out_id,u.unit_id)<(%s::date,%s,%s)';args.extend((day,ident,uid))
    cap=25000 if export else 50
    cur.execute(sql+' ORDER BY d.dispatch_date DESC,d.stock_out_id DESC,u.unit_id DESC LIMIT %s',(*args,cap+1))
    rows=cur.fetchall()
    if export and len(rows)>cap:raise ValueError('More than 25,000 dispatch rows; narrow date filters.')
    r=rows[:cap];next_key=None
    if len(rows)>cap:
        last=r[-1];next_key='|'.join((last['Dispatch date'].isoformat(),last['Dispatch ID'],last['id']))
    return {'rows':r,'next':next_key}

def inventory_export(cur,grants,page,q,fmt):
    from .reports import workbook
    from io import BytesIO,StringIO
    import csv
    sql,args,_,_=scoped(grants,page,{**dict(q),'scope':''})
    cur.execute(sql+"""SELECT serial AS "Serial",location AS "Location",route AS "Entry type",equipment AS "Equipment",product_type AS "Product type",brand AS "Brand",model AS "Model",size AS "Size",wo AS "Work Order",status AS "WO Status",received AS "Received",age AS "Age days",allocation AS "Allocation",stock_in_id AS "Stock In ID" FROM filtered ORDER BY id LIMIT 25001""",args)
    rows=cur.fetchall()
    if len(rows)>25000:raise ValueError('More than 25,000 units; narrow date or product filters.')
    headers=['Serial','Location','Entry type','Equipment','Product type','Brand','Model','Size','Work Order','WO Status','Received','Age days','Allocation','Stock In ID']
    if fmt=='csv':
        if page!='Stock Book':raise ValueError('CSV is available for Stock Book')
        out=StringIO(newline='')
        def safe(v):
            if isinstance(v,str) and v.startswith(('=','+','-','@','\t','\r')):return "'"+v
            return v
        writer=csv.writer(out);writer.writerow(headers)
        writer.writerows([safe(r.get(k,'')) for k in headers] for r in rows)
        return BytesIO(out.getvalue().encode('utf-8-sig'))
    if fmt!='xlsx' or page!='Dashboard':raise ValueError('Unsupported export')
    result=inventory(cur,grants,page,{**dict(q),'scope':'','summary':'1','after':'','group':'0'})
    recent=recent_dispatch(cur,grants,page,q,export=True)['rows']
    tabs=[('KPI Summary',['Metric','Units'],list(result['counts'].items())),
          ('Inventory Serial Detail',headers,[[r[k] for k in headers] for r in rows])]
    for k,title,h in [
        ('locations','Warehouse Summary',['Location','Free','Engaged']),
        ('aging','Age Buckets',['Age','Free','Engaged']),
        ('timeline','Receiving Period',['Period','Free','Engaged']),
        ('oldest','Oldest Free Products',['Equipment','Model','Location','Units','Oldest days']),
        ('equipment','Free Stock by Equipment',['Equipment','Units']),
        ('engaged','Engaged Products',['Work Order','Equipment','Units']),
        ('tracker','Tracker Stage Summary',['Route','Stage','Lines','Units'])]:
        if k in result:tabs.append((title,h,[[r.get(col) for col in h] for r in result[k]]))
    h=['Dispatch date','Dispatch ID','Work Order','WO Status','Equipment','Model','Serial','Location','Route','Mode']
    tabs.append(('Dispatch History',h,[[r.get(col) for col in h] for r in recent]))
    tabs.append(('Notes',['Scope','Explanation'],[
        ['Inventory','On hand only; receipt filters applied.'],
        ['Dispatch','Separate dispatch date range; same product, location and order filters.'],
        ['Receiving period','Latest 60 groups.'],['Oldest/Equipment','Top 20 groups.'],['Engaged','Top 30 groups.'],
        ['Tracker','Route-authorized stage summary, independent of stock filters.'],
        ['Finance','No costs, prices or margins included.']]))
    return workbook(tabs)

def fabrication_master(cur,token,grants,q):
    if 'Fabrication' not in allowed_routes(grants,'Product Master'):raise PermissionError('ACCESS_DENIED: Fabrication')
    f=filters(q)
    cur.execute('SELECT public.c2_fabrication_master_read(%s,%s,%s,%s,%s,%s) AS result',
        (digest(token),f['q'],f['after'],f['productType'],f['brand'],f['model']))
    return cur.fetchone()['result']


def master_lookup(cur,grants,page,q):
    if page not in ('Stock In','Work Orders','Product Master'):raise ValueError('Invalid master lookup page')
    if 'Bought Out' not in allowed_routes(grants,page):raise PermissionError('ACCESS_DENIED: Bought Out')
    if not isinstance(q,str) or len(q)>150:raise ValueError('Search too long.')
    cur.execute("""SELECT product_id AS "productId",equipment_name AS "equipmentName",product_type AS "productType",
        brand,model,source_model AS "supplierModel",size_capacity AS "sizeCapacity"
        FROM products WHERE active
        AND (strpos(lower(concat_ws(' ',equipment_name,brand,model,source_model)),lower(%s))>0
        OR strpos(public.c2_model_key(model),public.c2_model_key(%s))>0
        OR strpos(public.c2_model_key(source_model),public.c2_model_key(%s))>0)
        ORDER BY CASE WHEN public.c2_model_key(model)=public.c2_model_key(%s) THEN 0 ELSE 1 END,model,brand,product_id LIMIT 50""",(q.strip(),q.strip(),q.strip(),q.strip()))
    return cur.fetchall()
