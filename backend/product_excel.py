"""Product Master Excel round trip, based on original R4 field contract.
Stable IDs, row versions, literal values only, no deletion by omitted rows.
"""
import io, zipfile, unicodedata, re
from datetime import date, datetime
from openpyxl import load_workbook, Workbook
from openpyxl.styles import Font, PatternFill
from .auth import can,digest
from .workspace import product_write
from .reports import workbook
from psycopg.errors import RaiseException

HEAD=('ProductID','EquipmentName','ProductType','MakeBrand','Model','SizeCapacity','CreatedAt','RowVersion')
FIELDS=('product_id','equipment_name','product_type','brand','model','size_capacity','created_day','row_version')
MAX_IMPORT=5000
def access(grants,write=False):
    for key in ('Product Master','Route: Bought Out','Report','Report: Product Master'):
        if not can(grants,key) or (write and grants.get(key)!='Edit'):
            raise PermissionError('ACCESS_DENIED: '+key)
def day(value):
    if isinstance(value,datetime):return value.date().isoformat()
    if isinstance(value,date):return value.isoformat()
    s=str(value or '').strip()
    return date.fromisoformat(s).isoformat() if s else ''
def model_key(s):return re.sub(r'\s+','',unicodedata.normalize('NFKC',s)).upper()
def current(cur,limit):
    cur.execute("""SELECT product_id,equipment_name,product_type,brand,model,size_capacity,
       created_at::date AS created_day,row_version FROM products WHERE active ORDER BY product_id LIMIT %s""",(limit+1,))
    rows=cur.fetchall()
    if len(rows)>limit:raise ValueError('Product dataset exceeds safe limit. Contact administrator.')
    return rows
def export(cur,grants):
    access(grants)
    rows=current(cur,25000)
    # Write-only workbook keeps memory bounded; use hidden keys like the original.
    b=Workbook(write_only=True);s=b.create_sheet('Product Master')
    s.freeze_panes='B2';s.column_dimensions['A'].hidden=True;s.column_dimensions['H'].hidden=True
    from openpyxl.cell import WriteOnlyCell
    cells=[]
    for i,x in enumerate(HEAD):
        c=WriteOnlyCell(s,value=x);c.font=Font(bold=True,color='213967')
        c.fill=PatternFill('solid',fgColor='DCE2EB' if i in (0,7) else 'DCEBD4');cells.append(c)
    s.append(cells)
    for r in rows:
        vals=[]
        for k in FIELDS:
            v=r[k]
            if isinstance(v,str):
                c=WriteOnlyCell(s,value=v);c.data_type='s';vals.append(c)
            else:vals.append(v)
        s.append(vals)
    s.auto_filter.ref='A1:H'+str(len(rows)+1)
    n=b.create_sheet('Instructions');n.append(['Instruction','What to do'])
    for row in [('Existing rows','Keep hidden ProductID and RowVersion unchanged.'),('New rows','Leave both hidden keys blank.'),('Models','Unique ignoring whitespace and case; formulas forbidden.'),('Date','CreatedAt is preserved for existing rows; new rows may leave it blank.'),('Deletion','Removing Excel rows does not delete records.'),('Validation','Validate first, then apply. All changes rollback if any row fails.'),('Limit','5000 rows per import, up to 200 changed rows per batch.')]:n.append(row)
    out=io.BytesIO();b.save(out);out.seek(0);return out
def read(raw):
    if not raw or len(raw)>4_000_000:raise ValueError('Use XLSX up to 4 MB.')
    try:
        with zipfile.ZipFile(io.BytesIO(raw)) as z:
            members=z.infolist()
            if len(members)>200 or sum(i.file_size for i in members)>22_000_000:raise ValueError('Workbook expands beyond safe size.')
            if any(i.filename.lower().endswith('vbaproject.bin') for i in members):raise ValueError('Macros not accepted.')
        b=load_workbook(io.BytesIO(raw),read_only=True,data_only=False,keep_links=False)
    except (zipfile.BadZipFile,KeyError,ValueError,OSError) as e:raise ValueError('Invalid or oversized XLSX.') from e
    try:
        if 'Product Master' not in b.sheetnames:raise ValueError('Expected Product Master worksheet.')
        s=b['Product Master'];s.reset_dimensions()
        s.calculate_dimension(force=True)
        if s.max_column>8:raise ValueError('Unexpected columns; keep the exact eight original headings.')
        rows=s.iter_rows(max_col=8)
        header=next(rows,())
        if tuple(c.value for c in header[:8])!=HEAD or (len(header)>8 and header[8].value is not None):raise ValueError('Keep the exact eight original column headings.')
        result=[]
        for i,row in enumerate(rows,2):
            if i>MAX_IMPORT+1:raise ValueError('Maximum 5000 data rows.')
            if any(c.data_type=='f' for c in row):raise ValueError(f'Row {i}: formulas are not accepted.')
            if len(row)>8 and row[8].value is not None:raise ValueError(f'Row {i}: unexpected column.')
            values=[c.value for c in row[:8]]
            if not any(v is not None and str(v).strip() for v in values):continue
            result.append((i,values))
        return result
    finally:b.close()
def plan(cur,grants,raw):
    access(grants)
    records=read(raw); existing={r['product_id']:r for r in current(cur,25000)}
    seen=set(); proposed={}; errors=[]; changes=[]; unchanged=0
    for line,v in records:
        try:
            ident,name,kind,brand,model,size=[str(x or '').strip() for x in v[:6]]
            d=day(v[6]);version=str(v[7] or '').strip()
            model=re.sub(r'\s+','',unicodedata.normalize('NFKC',model))
            if any(len(x)>n or '\x00' in x or x.startswith(('=','+','@')) for x,n in zip((ident,name,kind,brand,model,size),(100,200,20,100,100,200))):raise ValueError('Invalid or overlong text.')
            if not name or not brand or not model or kind not in ('STD','Spare','Other'):raise ValueError('Equipment, brand, model and STD/Spare/Other required.')
            if ident:
                if ident in seen:raise ValueError('Repeated ProductID.')
                seen.add(ident);old=existing.get(ident)
                if not old or str(old['row_version'])!=version:raise ValueError('Unknown, archived or changed product. Download again.')
                if d!=day(old['created_day']):raise ValueError('Existing CreatedAt is preserved by the native migration.')
            elif version:raise ValueError('New rows require blank RowVersion.')
            elif d and d!=date.today().isoformat():raise ValueError('Leave CreatedAt blank for new rows; server supplies current date.')
            key=(name.casefold(),kind,brand.casefold(),model_key(model))
            if key in proposed:raise ValueError('Repeated four-field master identity; review duplicate rows.')
            proposed[key]=line
            data={'action':'update' if ident else 'create','id':ident,'version':int(version) if ident else 0,'name':name,'type':kind,'brand':brand,'model':model,'size':size}
            if ident and [name,kind,brand,model,size]==[str(old[k] or '') for k in FIELDS[1:6]]:unchanged+=1;continue
            changes.append((line,data))
        except (ValueError,TypeError) as e:errors.append({'row':line,'message':str(e)})
    if len(changes)>200:errors.append({'row':0,'message':'Limit 200 changed/new rows per batch; split changed rows without deleting records.'})
    return changes,{'ok':not errors,'added':sum(d['action']=='create' for _,d in changes),'updated':sum(d['action']=='update' for _,d in changes),'unchanged':unchanged,'errors':errors[:250],
                    'preview':[{'row':n,'action':d['action'],'equipment':d['name'],'model':d['model']} for n,d in changes[:200]]}
def process(cur,token,grants,raw,apply):
    access(grants,True)
    changes,result=plan(cur,grants,raw)
    if not result['ok']:return result
    # Run the exact same controlled DB write checks in validation, then roll back.
    # On apply the outer transaction commits only when every row succeeds.
    if not changes:return result
    cur.execute('SAVEPOINT product_bulk')
    try:
        for line,data in changes:
            try:
                saved=product_write(cur,token,grants,data)
                cur.execute('SELECT model,source_model FROM products WHERE product_id=%s',(saved['id'],))
                actual=cur.fetchone()
                for preview in result['preview']:
                    if preview['row']==line:preview['model']=actual['model'];preview['supplierModel']=actual['source_model'];break
            except (RaiseException,ValueError,PermissionError) as e:
                cur.execute('ROLLBACK TO SAVEPOINT product_bulk')
                return dict(result,ok=False,errors=[{'row':line,'message':str(e).splitlines()[0]}])
        if not apply:cur.execute('ROLLBACK TO SAVEPOINT product_bulk')
        cur.execute('RELEASE SAVEPOINT product_bulk')
    except Exception:
        cur.execute('ROLLBACK TO SAVEPOINT product_bulk');raise
    return result
