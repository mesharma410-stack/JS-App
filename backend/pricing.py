"""C2 restricted pricing. Unknown is NULL; zero is a known explicit value."""
from datetime import date
from decimal import Decimal,InvalidOperation
from psycopg.types.json import Jsonb
from .auth import can,digest
from .c2_read import allowed_routes
from .workspace import body,text

PRICES="""WITH lines AS (
 SELECT w.work_order_number AS number,w.status,w.sales_person AS sales,w.order_type AS type,w.creation_date AS day,
 l.line_id AS id,l.row_version::text AS "lineVersion",l.entry_type AS route,l.equipment_name AS product,l.model,l.planned_qty AS qty,
 coalesce(p.revision,0) AS revision,
 CASE WHEN coalesce(p.purchase_set,p.purchase_unit_price IS NOT NULL) THEN p.purchase_unit_price ELSE a.unit_cost END AS purchase,
 CASE WHEN coalesce(p.selling_set,p.selling_unit_price IS NOT NULL) THEN p.selling_unit_price END AS selling,
 (NOT coalesce(p.purchase_set,p.purchase_unit_price IS NOT NULL) AND a.unit_cost IS NOT NULL) AS "autoPurchase",
 p.updated_at AS "updatedAt",p.updated_by AS "updatedBy"
 FROM work_order_lines l JOIN work_orders w USING(work_order_id)
 LEFT JOIN work_order_pricing p ON p.line_id=l.line_id AND p.active
 LEFT JOIN LATERAL(SELECT CASE WHEN count(*)>0 AND bool_and(r.unit_cost IS NOT NULL AND (r.cost_provided IS TRUE OR r.unit_cost>0)) AND sum(r.declared_qty)>0
 THEN round(sum(r.declared_qty*r.unit_cost)/sum(r.declared_qty),2) END AS unit_cost FROM stock_receipts r WHERE r.active AND r.work_order_line_id=l.line_id)a ON true
 WHERE w.active AND l.active AND l.entry_type=ANY(%s)"""
def read(cur,grants,q,management=False):
    page='Management Pricing Dashboard' if management else 'Pricing'
    routes=allowed_routes(grants,page)
    if management and len(routes)!=2:raise PermissionError('ACCESS_DENIED: Both material routes required')
    sql=PRICES;args=[routes]
    for key,col in [('number','w.work_order_number'),('sales','w.sales_person'),('type','w.order_type'),('route','l.entry_type')]:
        v=text(q,key,110)
        if v:sql+=' AND '+col+'=%s';args.append(v)
    for key,op in [('from','>='),('to','<=')]:
        v=text(q,key,10)
        if v:sql+=' AND w.creation_date '+op+' %s';args.append(date.fromisoformat(v))
    if not management and not text(q,'number',110):raise ValueError('Select a Work Order.')
    sql+=') '
    after=text(q,'after',150)
    cur.execute(sql+'''SELECT *,CASE WHEN purchase IS NOT NULL THEN qty*purchase END AS "Purchase total",CASE WHEN selling IS NOT NULL THEN qty*selling END AS "Selling total",CASE WHEN purchase IS NOT NULL AND selling IS NOT NULL THEN qty*(selling-purchase) END AS "Gross profit" FROM lines WHERE id>%s ORDER BY id LIMIT %s''',[*args,after,151 if not management else 51])
    rows=cur.fetchall();limit=150 if not management else 50
    if not management and len(rows)>limit:raise ValueError('Too many pricing rows.')
    result={'rows':rows[:limit],'next':rows[limit-1]['id'] if len(rows)>limit else None}
    if management:
        # Incomplete booked amounts stay explicitly incomplete. Cancelled/held rows remain visible in detail.
        active=" WHERE lower(trim(status)) NOT IN ('cancel','cancelled','canceled')"
        cur.execute(sql+'''SELECT count(*) AS lines,count(*) FILTER(WHERE purchase IS NULL OR selling IS NULL) AS incomplete,
          count(DISTINCT number) AS orders,sum(qty*purchase) AS purchase_known,sum(qty*selling) AS selling_known,
          sum(qty*(selling-purchase)) FILTER(WHERE purchase IS NOT NULL AND selling IS NOT NULL) AS profit_known FROM lines'''+active,args);result['totals']=cur.fetchone()
        for key,group in [('monthly',"to_char(day,'YYYY-MM')"),('sales','sales')]:
            cur.execute(sql+'SELECT '+group+' AS "Group",sum(qty*selling) AS "Known booked selling",count(*) FILTER(WHERE selling IS NULL) AS "Missing selling lines" FROM lines'+active+' GROUP BY 1 ORDER BY 1 LIMIT 120',args);result[key]=cur.fetchall()
    return result
def validate(grants,raw):
    if grants.get('Pricing')!='Edit':raise PermissionError('ACCESS_DENIED: Pricing Edit required')
    d=body(raw);rows=d.get('items')
    if not isinstance(rows,list) or not 1<=len(rows)<=150:raise ValueError('Select 1–150 pricing rows')
    result=[];seen=set()
    for r in rows:
        r=body(r);ident=text(r,'id',150,True)
        if ident in seen:raise ValueError('Duplicate pricing line')
        seen.add(ident);rev=text(r,'revision',20,True);lv=text(r,'lineVersion',25,True)
        if not rev.isdecimal() or not lv.isdecimal() or int(lv)<1:raise ValueError('Invalid row revision')
        x={'id':ident,'revision':rev,'lineVersion':lv}
        for k in ('purchase','selling'):
            v=text(r,k,30)
            if not v:x[k]='';continue
            try:
                n=Decimal(v)
                if not n.is_finite() or not 0<=n<=10000000000 or n!=n.quantize(Decimal('.01')):raise ValueError()
            except (InvalidOperation,ValueError):raise ValueError('Enter a nonnegative price with at most two decimals.')
            x[k]=str(n)
        result.append(x)
    return {'number':text(d,'number',110,True),'items':result}
def write(cur,token,grants,raw):
    cur.execute('SELECT public.c2_price_write(%s,%s) AS result',(digest(token),Jsonb(validate(grants,raw))))
    return cur.fetchone()['result']
