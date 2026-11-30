"""Private XLSX company template import: validate entire file before any durable write."""
import io, re, zipfile, unicodedata
from datetime import date,datetime
from openpyxl import load_workbook
from psycopg.types.json import Jsonb
from psycopg.errors import RaiseException
from .auth import digest
from .product_excel import access
HEAD=('EquipmentName','ProductType','MakeBrand','Model','SizeCapacity','DefaultUnitCost','CreatedAt')
def clean(v):return str(v if v is not None else '').strip()
def key(v):return re.sub(r'\s+','',unicodedata.normalize('NFKC',clean(v))).upper()
def read(raw):
    if not raw or len(raw)>4_000_000:raise ValueError('Choose an XLSX under 4 MB.')
    try:
        with zipfile.ZipFile(io.BytesIO(raw)) as z:
            if len(z.infolist())>200 or sum(i.file_size for i in z.infolist())>22_000_000 or any('vbaproject' in i.filename.lower() or 'externallinks/' in i.filename.lower() for i in z.infolist()):raise ValueError('Unsafe workbook.')
        b=load_workbook(io.BytesIO(raw),read_only=True,data_only=False,keep_links=False)
    except Exception as e:raise ValueError('Invalid or oversized XLSX.') from e
    try:
        if 'Product Master' not in b.sheetnames:raise ValueError('Missing Product Master sheet.')
        s=b['Product Master'];s.reset_dimensions();s.calculate_dimension(force=True)
        if s.max_column>32 or s.max_row>10001:raise ValueError('Unexpected used range.')
        it=s.iter_rows();header=next(it,())
        if tuple(c.value for c in header[:7])!=HEAD or any(c.value is not None and clean(c.value) for c in header[7:]):raise ValueError('Expected company template: '+', '.join(HEAD))
        rows=[];errors=[];seen={};warnings=[]
        for i,rr in enumerate(it,2):
            vals=[c.value for c in rr]
            if not any(clean(v) for v in vals):continue
            if i>1001:raise ValueError('Maximum 1000 company master rows per file.')
            if any(c.data_type=='f' for c in rr) or any(clean(v) for v in vals[7:]):errors.append({'row':i,'message':'Formula or unexpected extra column.'});continue
            vals=(vals+[None]*7)[:7]
            n,t,bn,m,size=map(clean,vals[:5]);m=re.sub(r'\s+','',unicodedata.normalize('NFKC',m))
            bad=[]
            for letter,label,v,lim in [('A','EquipmentName',n,200),('B','ProductType',t,20),('C','MakeBrand',bn,100),('D','Model',m,100),('E','SizeCapacity',size,200)]:
                if (letter!='E' and not v) or len(v)>lim or '\x00' in v or v.startswith(('=','+','@')):bad.append(letter+': '+label+' missing or invalid')
            if t not in ('STD','Spare','Other'):bad.append('B: choose STD, Spare or Other')
            try:
                rawday=vals[6];dt=rawday.date().isoformat() if isinstance(rawday,datetime) else rawday.isoformat() if isinstance(rawday,date) else date.fromisoformat(clean(rawday)).isoformat() if clean(rawday) else ''
            except ValueError:bad.append('G: invalid CreatedAt date');dt=''
            if bad:errors.append({'row':i,'message':'; '.join(bad)});continue
            k=(n.casefold(),t,bn.casefold(),key(m))
            if k in seen:
                if seen[k]['size']!=size:errors.append({'row':i,'message':'Same red-header identity with different size; review both rows.'})
                else:warnings.append({'row':i,'message':'Identical red-header identity and size; duplicate skipped.'})
                continue
            x={'row':i,'name':n,'kind':t,'brand':bn,'model':m,'size':size,'created':dt}
            seen[k]=x;rows.append(x)
        return rows,errors,warnings
    finally:b.close()
def process(cur,token,grants,raw,apply):
    access(grants,True)
    rows,errors,warnings=read(raw)
    result={'ok':not errors,'added':0,'updated':0,'unchanged':len(warnings),'errors':errors,'preview':[],'warnings':warnings,'validRows':len(rows)}
    if errors:return result
    if not rows:return dict(result,ok=False,errors=[{'row':0,'message':'No valid rows.'}])
    cur.execute('SAVEPOINT company_master')
    try:
        cur.execute('SELECT public.c2_company_master_batch(%s,%s) AS result',(digest(token),Jsonb(rows)))
        result=cur.fetchone()['result']
    except RaiseException as e:
        cur.execute('ROLLBACK TO SAVEPOINT company_master');cur.execute('RELEASE SAVEPOINT company_master')
        return {'ok':False,'added':0,'updated':0,'unchanged':0,'errors':[{'row':0,'message':str(e).splitlines()[0]}],'preview':[],'warnings':warnings}
    if not apply:cur.execute('ROLLBACK TO SAVEPOINT company_master')
    cur.execute('RELEASE SAVEPOINT company_master')
    result['warnings']=warnings;result['unchanged']+=len(warnings);return result
