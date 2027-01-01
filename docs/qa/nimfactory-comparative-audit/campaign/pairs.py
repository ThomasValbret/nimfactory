from summarize import *
import math
def analyze():
 rows=list(csv.DictReader((RES/'comparison.csv').open()))
 matched=[]
 for lhs,rhs in [('standard','NF2'),('compact','NF2'),('standard','compact'),('cloud','NF2'),('cloud','compact')]:
  def sel(c):return {(r['scenario'],r['id'].rsplit('_',1)[1]):r for r in rows if r['population']=='commun' and r['config']==c}
  x,y=sel(lhs),sel(rhs);same=sorted(set(x)&set(y))
  both=[k for k in same if x[k]['success']==y[k]['success']=='1']
  loss=sum(x[k]['success']=='0' and y[k]['success']=='1' for k in same)
  win=sum(x[k]['success']=='1' and y[k]['success']=='0' for k in same)
  matched.append(dict(left=lhs,right=rhs,n=len(same),left_only=win,right_only=loss,both=len(both),neither=len(same)-win-loss-len(both),left_microUSD_both=sum(int(x[k]['microUSD']) for k in both),right_microUSD_both=sum(int(y[k]['microUSD']) for k in both),both_ids=' '.join(k[0]+'#'+k[1] for k in both)))
 csvout('pairs.csv',matched)
 details=[]
 for sid in dataset():
  d=dict(scenario=sid)
  for c in ('standard','compact','NF2','cloud'):
   a=[r for r in rows if r['population']=='commun' and r['config']==c and r['scenario']==sid]
   d[c+'_n']=len(a);d[c+'_ok']=sum(int(r['success']) for r in a)
  details.append(d)
 csvout('per_scenario.csv',details)
 log=read(RES/'fanout.json')
 for r in log:
  if r['command']=='resume' or r['rep']<3:
   assert r['response']['outputs']['out']==dict(count=r['n'],items=[dict(batch=23,label='lab',branch='lane'+str(k)) for k in range(r['n'])])
  else:assert r['response']['status']=='interrupted'
 for n in (2,4):
  for mode in ('sequential','concurrent'):
   a=[r for r in log if r['mode']==mode and r['n']==n and r['rep']<3]
   print(mode,n,statistics.median(r['seconds'] for r in a),[r['response']['peak_concurrent_invocations'] for r in a])
if __name__=='__main__':analyze()
