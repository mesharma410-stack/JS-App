"""Allocated receipt candidate and batch validation. SQL performs atomic business checks."""
from datetime import date
from decimal import Decimal,InvalidOperation
from psycopg.types.json import Jsonb
from .auth import can,digest
from .workspace import text,body
from .tracker import ROUTES,LOCATIONS

def access(grants,route,write=False):
    if route!='Bought Out':raise ValueError('Fabrication receiving must use Tracker → Packing.')
    for key in ('Stock In','Route: '+route):
        if not can(grants,key) or (write and grants.get(key)!='Edit'):raise PermissionError('ACCESS_DENIED: '+key)

def read(cur,token,grants,q):
    route=text(q,'route',20,True);access(grants,route)
    cur.execute('SELECT public.c2_receipt_candidates(%s,%s,%s) AS result',(digest(token),text(q,'number',110,True),route))
    return cur.fetchone()['result']

def validate(grants,raw):
    data=body(raw);route=text(data,'route',20,True);access(grants,route,True)
    loc=text(data,'location',100,True)
    if loc not in LOCATIONS:raise ValueError('Choose a warehouse')
    rows=data.get('items')
    if not isinstance(rows,list) or not 1<=len(rows)<=60:raise ValueError('Select 1 to 60 receipt lines')
    ids=set();serials=set();items=[]
    for row in rows:
        row=body(row);ident=text(row,'id',150,True);version=text(row,'version',25,True);qty=row.get('qty')
        if ident in ids or not version.isdecimal() or int(version)<1:raise ValueError('Duplicate line or invalid version')
        ids.add(ident)
        sr=row.get('serials')
        if type(qty) is not int or not 1<=qty<=500 or not isinstance(sr,list) or len(sr)!=qty:raise ValueError('Quantity must equal serial count')
        cleaned=[]
        for s in sr:
            s=text({'serial':s},'serial',100,True)
            if s.lower() in serials:raise ValueError('Duplicate serial')
            serials.add(s.lower());cleaned.append(s)
        try:
            cost=Decimal(text(row,'cost',30,True))
            if not cost.is_finite() or not 0<=cost<=10000000000 or cost!=cost.quantize(Decimal('.01')):raise ValueError()
        except (InvalidOperation,ValueError):raise ValueError('Invalid unit cost')
        items.append({'id':ident,'version':version,'qty':qty,'serials':cleaned,'cost':str(cost),'remarks':text(row,'remarks',600),'vendor':text(row,'vendor',140)})
    if len(serials)>2000:raise ValueError('Maximum 2000 serials per batch')
    return {'number':text(data,'number',110,True),'route':route,'location':loc,'date':date.fromisoformat(text(data,'date',10,True)).isoformat(),'items':items}

def write(cur,token,grants,raw):
    cur.execute('SELECT public.c2_receive_allocated(%s,%s) AS result',(digest(token),Jsonb(validate(grants,raw))))
    return cur.fetchone()['result']
