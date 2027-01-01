"""Index statique reproductible du sous-arbre Nim. Aucune exécution des sources."""
from pathlib import Path
import argparse, csv, re, hashlib, collections as C, posixpath, json

a=argparse.ArgumentParser()
a.add_argument('--root',type=Path,default=Path('/tmp/nfc27'))
a.add_argument('--out',type=Path,default=Path(__file__).resolve().parents[1]/'results')
args=a.parse_args()
ids={'main':'10a1b48c9404950ad531e198e226d9785a709b24','nimfactory2':'c61d726e381c71d4dfe236f7a147155abde94ab5'}
summary={}
tables=C.defaultdict(list)
def digest(file):return hashlib.sha256(file.read_bytes()).hexdigest()
def clean(s):
    # Approximation lexicale, sans résolution de macros ni de conditions de compilation.
    s=re.sub(r'""".*?"""',lambda m:'\n'*m[0].count('\n'),s,flags=re.S)
    s=re.sub(r'"(?:\\.|[^"\\\n])*"|#[^\n]*','',s)
    return s
def imports(s):
    s=re.sub(r'(,|\[)\s*\n\s*',r'\1',s)
    for m in re.finditer(r'^[ \t]*(import|include|from)\s+([^\n]+)',s,re.M):
        line=m[2].split(' except ')[0].split(' import ')[0]
        line=re.sub(r'\b as [\w]+','',line)
        line=re.sub(r'([.\w/]+/)\[([^\]]+)\]',lambda m:','.join(m[1]+v.strip() for v in m[2].split(',')),line)
        for part in line.split(','):
            p=part.strip().split(' ')[0]
            if p: yield m[1],p
def local(name,src,allmodules):
    src=src.removesuffix('.nim')
    choices=[src,posixpath.normpath(posixpath.join(posixpath.dirname(name),src))]
    for path in choices:
        if path.removeprefix("../src/") in allmodules:return path.removeprefix("../src/")
def closure(root,graph):
    seen=set()
    todo=[root]
    while todo:
        n=todo.pop()
        if n not in seen:
            seen.add(n)
            todo.extend(graph.get(n,set())-seen)
    return seen
def refs(s):return C.Counter(t[0]+t[1:].lower().replace('_','') for t in re.findall(r'\b[A-Za-z][A-Za-z0-9_]*',s))
for branch,sha in ids.items():
    repo=args.root/branch
    identity=dict(candidate=branch,sha=sha)
    for f in [repo/'README.md',repo/'docs/WORKING_DOCUMENT.md']+(sorted((repo/'docs/architecture').rglob('*.md')) if branch=='nimfactory2' else [repo/'docs/ARCHITECTURE.md',repo/'docs/M12_P2_AGENT_INTEGRATION_PLAN.md',repo/'docs/PROVIDERS.md']):
        tables['documents'].append(dict(**identity,path=str(f.relative_to(repo)),sha256=digest(f),lines=len(f.read_text().splitlines())))
    src=repo/'src'
    mods={p.relative_to(src).with_suffix('').as_posix():p for p in sorted(src.rglob('*.nim'))}
    deps=C.defaultdict(set)
    rev=C.defaultdict(set)
    tests=C.defaultdict(set)
    ext=C.defaultdict(set)
    edges=C.Counter()
    sources={}
    uses=C.Counter()
    testuses=C.Counter()
    for name,p in mods.items():
        s=clean(p.read_text())
        sources[name]=s
        uses.update(refs(s))
        for kind,m in imports(s):
            target=local(name,m,mods)
            if target:
                if target not in deps[name]:
                    edges[(name,target)]+=1
                deps[name].add(target)
                rev[target].add(name)
            else:ext[name].add(m)
            tables['imports'].append(dict(**identity,source=name,kind=kind,literal=m,resolved=target or ''))
    for f in sorted((repo/'tests').rglob('*.nim')):
        filename=f.relative_to(repo).as_posix()
        if 'omnitest' in filename.lower(): continue
        s=clean(f.read_text())
        testuses.update(refs(s))
        for _,m in imports(s):
            target=local('../'+filename,m,mods)
            if target:tests[target].add(filename)
    entry=['nimfactory_cli','nimfactory_studio','nimfactory/studio/client'] if branch=='main' else ['nf','nfstudio']
    closures={e:closure(e,deps) for e in entry}
    active=set.union(*closures.values())
    displays=[]
    for name,p in mods.items():
        text=p.read_text()
        s=sources[name]
        signature_regex=r'^(proc|func|method|macro|converter|iterator|template)\s+([A-Za-z]\w*)(\*?)'
        procs=list(re.finditer(signature_regex,s,flags=re.M))
        branches=r'\b(?:if|elif|when|case|of|for|while|except)\b'
        for i,m in enumerate(procs):
            length=procs[i+1].start() if i+1<len(procs) else len(s)
            body=s[m.start():length]
            lineno=s[:m.start()].count('\n')+1
            ident=m[2][0]+m[2][1:].replace('_','').lower()
            tables['symbols'].append(dict(**identity,module=name,line=lineno,kind=m[1],symbol=m[2],exported=int(bool(m[3])),span=body.count('\n'),branch_tokens=len(re.findall(branches,body)),occurrences_src=uses[ident],occurrences_tests=testuses[ident]))
        item=dict(**identity,module=name,sha256=digest(p),loc=len(text.splitlines()),nonempty_noncomment=sum(bool(v.strip()) and not v.lstrip().startswith('#') for v in text.splitlines()),bytes=p.stat().st_size,procedures=len(procs),exports=len([x for x in procs if x[3]]),branch_tokens=len(re.findall(branches,s)),imports_local=len(deps[name]),imported_by=len(rev[name]),imports_ext=' '.join(sorted(ext[name])),entrypoints=' '.join(e for e,desc in closures.items() if name in desc),test_imports=len(tests[name]),test_files=' '.join(sorted(tests[name])))
        displays.append(item)
        tables['modules'].append(item)
    s={col:sum(item[col] for item in displays) for col in ['loc','nonempty_noncomment','bytes','procedures','exports','branch_tokens','imports_local']}
    s.update(dict(sha=sha,nim_files=len(mods),no_direct_test_import=sum(not tests[n] for n in mods),not_reachable=sorted(set(mods)-active),reachability={k:len(v) for k,v in closures.items()},external_imports=sorted(set.union(*ext.values())),by_directory={}))
    for row in displays:
        d=posixpath.dirname(row['module']) or '.'
        agg=s['by_directory'].setdefault(d,dict(nim_files=0,loc=0))
        agg['nim_files']+=1
        agg['loc']+=row['loc']
    summary[branch]=s
    print(branch,{k:v for k,v in s.items() if k not in ['by_directory','external_imports']})
    print(s['external_imports'])
    print(s['by_directory'])
for key,rows in tables.items():
    with (args.out/('architecture_'+key+'.csv')).open('w',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)
(args.out/'architecture.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2,sort_keys=True)+'\n')
