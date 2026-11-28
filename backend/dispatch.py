"""Stock Out candidate query and validated native dispatch/reversal."""
from datetime import date
from psycopg.types.json import Jsonb
from .auth import can,digest
from .workspace import body,text
from .tracker import LOCATIONS

def require(grants,write=False):
    if not can(grants,'Stock Out') or (write and grants.get('Stock Out')!='Edit'):
        raise PermissionError('ACCESS_DENIED: Stock Out')
    if not any(can(grants,'Route: '+r) for r in ('Bought Out','Fabrication')):
        raise PermissionError('ACCESS_DENIED: Route required')

def read(cur,token,grants,q):
    require(grants)
    location=text(q,'location',100,True)
    if location not in LOCATIONS:raise ValueError('Choose a warehouse')
    cur.execute('SELECT public.c2_dispatch_candidates(%s,%s,%s) AS result',(digest(token),text(q,'number',110,True),location))
    return cur.fetchone()['result']

def validate(grants,raw):
    require(grants,True)
    d=body(raw);action=text(d,'action',10,True)
    if action=='reverse':
        v=text(d,'version',25,True)
        if not v.isdecimal() or int(v)<1:raise ValueError('Invalid dispatch version')
        return {'action':action,'id':text(d,'id',150,True),'version':v}
    if action!='create':raise ValueError('Invalid dispatch action')
    loc=text(d,'location',100,True);mode=text(d,'mode',10,True)
    if loc not in LOCATIONS or mode not in ('Partial','Complete'):raise ValueError('Invalid dispatch details')
    raw_serials=d.get('serials')
    if not isinstance(raw_serials,list) or not 1<=len(raw_serials)<=500:raise ValueError('Choose 1 to 500 serials')
    serials=[text({'serial':s},'serial',100,True) for s in raw_serials]
    if len(set(s.lower() for s in serials))!=len(serials):raise ValueError('Duplicate serials')
    return {'action':action,'number':text(d,'number',110,True),'location':loc,'mode':mode,
            'date':date.fromisoformat(text(d,'date',10,True)).isoformat(),'serials':serials}

def write(cur,token,grants,raw):
    cur.execute('SELECT public.c2_dispatch_write(%s,%s) AS result',(digest(token),Jsonb(validate(grants,raw))))
    return cur.fetchone()['result']
