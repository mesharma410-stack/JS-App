"""Native route-scoped C2 tracker. The SQL functions reauthorize and serialize writes."""
from datetime import date
from decimal import Decimal, InvalidOperation
from .auth import can, digest
from .workspace import text, body
from psycopg.types.json import Jsonb

ROUTES=('Bought Out','Fabrication')
LOCATIONS=('Bapu Nagar warehouse','Bakrol warehouse','Bapu Nagar showroom')

def access(grants, route, write=False):
    if route not in ROUTES: raise ValueError('Invalid tracker route')
    for key in ('Work Order Tracker','Route: '+route):
        if not can(grants,key) or (write and grants.get(key)!='Edit'):
            raise PermissionError('ACCESS_DENIED: '+key)

def read(cur, token, grants, query):
    number=text(query,'number',110,True)
    route=text(query,'route',20,True)
    access(grants,route)
    cur.execute('SELECT public.c2_tracker_read(%s,%s,%s) AS result',(digest(token),number,route))
    return cur.fetchone()['result']

def validate(grants, raw):
    data=body(raw)
    route=text(data,'route',20,True)
    access(grants,route,True)
    stage=text(data,'stage',80,True)
    number=text(data,'number',110,True)
    note=text(data,'note',300)
    packing=route=='Fabrication' and stage=='Packing'
    if packing and grants.get('Stock In')!='Edit': raise PermissionError('ACCESS_DENIED: Stock In Edit is required for Packing')
    items=data.get('items')
    if not isinstance(items,list) or not 1<=len(items)<=(60 if packing else 130):
        raise ValueError('Select product lines within the batch limit')
    seen=set(); serial_seen=set(); result=[]
    for i in items:
        i=body(i)
        ident=text(i,'id',150,True)
        stamp=text(i,'stamp',220,True)
        if ident in seen: raise ValueError('Duplicate line')
        seen.add(ident)
        row={'id':ident,'stamp':stamp}
        if packing:
            serials=i.get('serials')
            if not isinstance(serials,list) or not 1<=len(serials)<=500:
                raise ValueError('Enter 1 to 500 serials per line')
            cleaned=[]
            for s in serials:
                s=text({'serial':s},'serial',100,True)
                if s.lower() in serial_seen: raise ValueError('Duplicate serial')
                serial_seen.add(s.lower()); cleaned.append(s)
            cost=text(i,'cost',30,True)
            try:
                d=Decimal(cost)
                if not d.is_finite() or not 0<=d<=10000000000 or d!=d.quantize(Decimal('.01')): raise ValueError()
            except (InvalidOperation,ValueError): raise ValueError('Enter a nonnegative cost with at most 2 decimal places')
            row.update(serials=cleaned,cost=str(d))
        result.append(row)
    data={'number':number,'route':route,'stage':stage,'note':note,'items':result}
    if packing:
        if len(serial_seen)>2000: raise ValueError('Maximum 2000 serials per batch')
        location=text(raw,'location',100,True)
        if location not in LOCATIONS: raise ValueError('Choose a warehouse')
        data.update(location=location,date=date.fromisoformat(text(raw,'date',10,True)).isoformat())
    return data

def write(cur,token,grants,data):
    data=validate(grants,data)
    cur.execute('SELECT public.c2_tracker_write(%s,%s) AS result',(digest(token),Jsonb(data)))
    return cur.fetchone()['result']
