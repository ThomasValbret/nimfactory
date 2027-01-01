from corpus import *
import csv,statistics,collections,math
RES=A/'results'
def read(p):return json.loads(Path(p).read_text())
def csvout(p,rows):
 with (RES/p).open('w',newline='') as f:
  w=csv.DictWriter(f,fieldnames=list(rows[0]));w.writeheader();w.writerows(rows)
def config(b,k,j):
 if j['mode']!='live':return 'rejeu' if b=='nimfactory2' else 'HTTP-simulé'
 if b=='nimfactory2':return 'NF2'
 if j['provider']=='local':return 'local'
 if j['provider']=='ollama':return 'cloud'
 return 'compact' if k.startswith('compact') else 'standard'
critical=['D1_pairs','D1_nim','D1_json','D2_python','D3_stock','D6_patch']
def population(id,sid,mode):
 if mode=='live':
  if sid=='D1_order':return 'clarification-binaire'
  if sid in ('E_wait','E_conflict'):return 'dialogue'
  if sid in ('D4_http','D5_gtk'):return 'interface'
  if sid in ('D6_migration','D6_repo'):return 'extension'
  if sid=='D2_go' and not id.endswith('_1'):return 'répétition-Go'
  return 'commun'
 if id.startswith('clean_'):return 'correction-banc'
 if id in dataset():return 'référence'
 if mode=='mutant':return 'mutation' if id!='F_explicit' else 'contre-épreuve'
 return 'diagnostic'
def stats(group):
 def tot(k):return sum(r[k] or 0 for r in group)
 n=len(group);s=tot('success');g=tot('done');cost=tot('microUSD')
 return dict(n=n,done=g,success=s,rate=round(s/n,4),false_positive=tot('false_positive'),ambiguous=tot('ambiguous'),false_negative_candidate=tot('false_negative_candidate'),non_done=n-g,est_microUSD=cost,unknown_microUSD=tot('unknown_microUSD'),failed_microUSD=sum(r['microUSD'] for r in group if not r['success']),microUSD_per_success=round(cost/s,1) if s else None,logical=tot('logical'),sent_or_settled=tot('sends'),input=tot('input'),cached_reported=tot('cached') if any(r['cached'] is not None for r in group) else None,output=tot('output'),median_s=round(statistics.median(r['seconds'] for r in group),3),sum_s=round(tot('seconds'),3),peak_kib=max(r['rssKiB'] for r in group),verdicts=dict(collections.Counter(r['status'] for r in group)))
def run():
 checkfile=RES/'delivery_recheck.json'
 archives={entry['id']:entry for entry in read(checkfile)['observations'] if entry['branch']=='nimfactory2'} if checkfile.exists() else {}
 rows=[];fails=[];ledger=read(RES/'reservations.json');st=read(RES/'structure.json');ev=read(RES/'evolution.json');sal=read(RES/'salvage.json')
 for b in SHA:
  for path in sorted((RES/b).glob('*.json')):
   j=read(path)
   if not isinstance(j,dict) or 'scenario' not in j or 'mode' not in j:continue
   sid=j['scenario'];k=path.stem;mode=j['mode'];g=config(b,k,j);cohort=population(k,sid,mode)
   p=j['build'];resp=p['response'];done=j['status']=='done'
   behavior=j.get('oracle',{}).get('passed') if j.get('oracle',{}).get('observations') else None
   shape=st.get(b+'/'+k,{})
   if k in ev:shape=ev[k]
   if sid=='D4_http':shape={'web':read(RES/'web_live.json').get(b,{}).get('passed',False)}
   if sid=='D5_gtk':shape={'gui':read(RES/'studio_live.json')['oracle']}
   actual=bool(behavior and all(shape.values()))
   if sid.startswith('E_') and mode=='live' and not k.endswith('amend_nimfactory2_1'):
    actual=j['status']=='needs_input' and not j.get('files')
   success=actual and (done or cohort=='dialogue')
   ambiguous=mode=='live' and sid=='D1_binary' and done and not actual
   fp=done and not actual and not ambiguous
   fn=not done and cohort!='dialogue' and (actual or any(r['external'] for r in sal.get(k,[])))
   entries=ledger.get(k,{}).get('calls',[])
   if mode=='live' and g!='local':
    if k not in ledger:raise ValueError(k)
    charges=j.get('effects',[]) if b!='main' else entries
   else:charges=[]
   def total(field):return sum(x.get(field) or 0 for x in charges)
   physical=len(j.get('calls',[])) if b=='main' else None
   logical=resp.get('new_provider_calls',resp.get('provider_calls',physical)) if b=='main' else len(j.get('effects',[]))
   files=j.get('files',{});sources={k:v for k,v in files.items() if b=='main' or k.startswith('source/')}
   fbytes=sum(v['bytes'] for v in files.values())
   events=j.get('events',[])
   model=({'local':'qwen3:4b','cloud':OM}.get(g,MODEL) if mode=='live' else 'simulation')
   if b=='main':
    repair=int(bool(resp.get('recovery_attempted'))) if 'recovery_attempted' in resp else None
    revisions=max(0,resp.get('current_plan_version',0)-1)
   else:
    repair=sum(e['kind']=='repairing' for e in events)
    revisions=sum(e['id']=='plan-reviewed' for e in charges)
   cost=sum(x['settled'] for x in entries);unknown=sum(x['unknown'] for x in entries)
   reason=resp.get('message') or p.get('stderr') or (events[-1]['data'].get('message','') if events and isinstance(events[-1]['data'],dict) else '')
   if fp:reason='Écart externe '+str(shape)+' / cas '+str([i for i,o in enumerate(j.get('oracle',{}).get('observations',[])) if not o['ok']])
   row=dict(id=k,branch=b,sha=SHA[b],scenario=sid,category=sid.split('_')[0],population=cohort,mode=mode,config=g,provider=j.get('provider') if mode=='live' else 'simulation',model=model,status=j['status'],rc=p['rc'],done=int(done),behavior=behavior,extra_controls=all(shape.values()) if shape else None,success=int(success),false_positive=int(fp),ambiguous=int(ambiguous),false_negative_candidate=int(fn),seconds=p['seconds'],rssKiB=p['rssKiB'],cpu_s=p['cpu'],logical=logical,relay_requests=physical,sends=len(charges) if mode=='live' and g!='local' else physical if b=='main' else 0,input=total('input') if charges else None,cached=total('cached') if charges and g!='cloud' else None,output=total('output') if charges else None,reserved_peak=max([x['reserve'] for x in entries],default=0),microUSD=cost,unknown_microUSD=unknown,repairs_or_flag=repair,revisions=revisions,source_files=len(sources),source_bytes=sum(v['bytes'] for v in sources.values()),tree_bytes=fbytes,archive_bytes=None,evidence=str(path.relative_to(A)))
   if b=='nimfactory2' and done:
    archive=Path(resp['receipt']['archive'])
    if k in archives and archives[k]['archive_sha256']==resp['receipt']['archiveSha256']:
     row['archive_bytes']=archives[k]['archive_bytes']
    elif archive.resolve().is_relative_to(W/'bench') and archive.is_file():
     row['archive_bytes']=archive.stat().st_size
   rows.append(row)
   if not success:fails.append({**{x:row[x] for x in ['branch','sha','id','scenario','population','status','microUSD','false_positive','false_negative_candidate','evidence']},'symptom':reason[:450]})
 csvout('comparison.csv',rows)
 live=[r for r in rows if r['mode']=='live']
 csvout('costs.csv',[{k:r[k] for k in ('id','branch','sha','scenario','config','provider','model','logical','relay_requests','sends','input','cached','output','reserved_peak','microUSD','unknown_microUSD','seconds','success')} for r in live])
 groups={}
 for g in sorted(set(r['config'] for r in rows)):
  items=[r for r in rows if r['config']==g]
  for name in sorted(set(r['population'] for r in items)):
   sub=[r for r in items if r['population']==name]
   groups[g+'/'+name]=stats(sub)
   if name=='commun':
    for tag in ('18','13'):
     part=[r for r in sub if (r['scenario'] in critical if tag=='18' else r['id'].endswith('_1'))]
     if part:groups[g+'/'+tag]=stats(part)
 groups['global_openai']=stats([r for r in live if r['provider']=='openai'])
 groups['global_ollama']=stats([r for r in live if r['provider']=='ollama'])
 save(RES/'failures.json',fails)
 coverage=[]
 for g in ['standard','compact','NF2','cloud','local']:
  for cat in sorted(set(r['category'] for r in live)):
   sub=[r for r in live if r['config']==g and r['category']==cat and r['population']=='commun']
   if sub:coverage.append(dict(config=g,category=cat,**{k:v for k,v in stats(sub).items() if k!='verdicts'}))
 csvout('categories.csv',coverage)
 save(RES/'summary.json',dict(sha=SHA,estimates=True,groups=groups,recorded=len(rows),unmatched_ledger=sorted(set(ledger)-set(r['id'] for r in live))))
 for k,v in groups.items():
  if k.split('/')[-1] in ['diagnostic','13','correction-banc','contre-épreuve']:continue
  print(k,*(v[t] for t in ['n','done','success','false_positive','false_negative_candidate','est_microUSD','failed_microUSD','microUSD_per_success','sent_or_settled','median_s']))
if __name__=='__main__':run()
