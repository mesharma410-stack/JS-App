"""Saved Work Order revision operations; no direct business-table writes."""
from .auth import can,digest
from .workspace import text,body
from psycopg.types.json import Jsonb
from psycopg.errors import RaiseException
def read(cur,token,grants,q):
    for k in ('Work Orders','Route: Bought Out','Route: Fabrication'):
        if not can(grants,k):raise PermissionError('ACCESS_DENIED: '+k)
    cur.execute('SELECT public.c2_revision_read(%s,%s) AS result',(digest(token),text(q,'number',110,True)))
    return cur.fetchone()['result']
def validate(grants,raw):
    for k in ('Work Orders','Route: Bought Out','Route: Fabrication'):
        if grants.get(k)!='Edit':raise PermissionError('ACCESS_DENIED: '+k)
    d=body(raw);meta=body(d.get('meta'));items=d.get('items')
    if not isinstance(items,list) or not 1<=len(items)<=130:raise ValueError('Enter 1–130 items.')
    version=d.get('version')
    if type(version) is not int or not 1<=version<=2147483647:raise ValueError('Invalid saved version.')
    header={k:text(meta,k,n) for k,n in [('workOrderNumber',110),('workOrderType',25),('workOrderDate',10),('deliveryDate',10),('salesPerson',120),('specs',100),('structure',180),('gasFitting',100),('quoteReference',120),('checkedBy',140)]}
    rows=[]
    for item in items:
        item=body(item);r={k:text(item,k,n) for k,n in [('lineId',150),('lineVersion',25),('productId',100),('entryType',20),('code',100),('description',1800),('size',200),('model',150),('brand',150),('section',120),('itemRemarks',600),('itemDescription',1800)]}
        qty=item.get('qty')
        if type(qty) is not int or not 0<=qty<=2147483647:raise ValueError('Quantity must be a nonnegative integer.')
        r['qty']=qty;rows.append(r)
    return {'version':version,'meta':header,'items':rows}
def write(cur,token,grants,raw,apply):
    data=validate(grants,raw)
    if not apply:cur.execute('SAVEPOINT wo_revision')
    try:
        cur.execute('SELECT public.c2_revise_wo(%s,%s) AS result',(digest(token),Jsonb(data)))
        result=cur.fetchone()['result']
    except RaiseException as e:
        if not apply:cur.execute('ROLLBACK TO SAVEPOINT wo_revision')
        raise ValueError(str(e).splitlines()[0]) from e
    if not apply:
        cur.execute('ROLLBACK TO SAVEPOINT wo_revision');cur.execute('RELEASE SAVEPOINT wo_revision')
        result['message']='Validation passed. Nothing saved.'
    return result
def duplicates(cur,token,grants):
    if not can(grants,'Work Orders') or not can(grants,'Route: Fabrication'):raise PermissionError('ACCESS_DENIED: Fabrication review')
    cur.execute('SELECT public.c2_fabrication_review(%s) AS result',(digest(token),));return cur.fetchone()['result']
