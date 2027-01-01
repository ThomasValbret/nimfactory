from core import *
def graph(n):
 branches=['lane'+str(i) for i in range(n)]
 nodes=[dict(id='fork',kind='map',control={'branches':branches})]
 edges=[]
 for k in branches:
  nodes.append(dict(id=k,handler='demo.slow@0.1'))
  edges.extend([{'from':'fork.branch','to':k+'.in'},{'from':k+'.out','to':'barrier.in_'+k}])
 nodes.append(dict(id='barrier',kind='join',control={'policy':'all_required','on_failure':'fail','on_late':'discard','on_cancel':'fail'}))
 nodes.append(dict(id='finish',kind='reduce',control=dict(function='concat',stable_order=True,commutative=False)))
 edges.append({'from':'barrier.out','to':'finish.in'})
 return {'schema':'nimfactory.graph/0.1','graph_id':'audit'+str(n),'version':1,'nodes':nodes,'entrypoints':[{'input':'start','to':'fork.in'}],'edges':edges,'outputs':{'out':'finish.out'},'loop_specs':[]}
def run():
 log=[]
 with tempfile.TemporaryDirectory(dir=W) as t:
  d=Path(t)
  save(d/'in.json',{'start':{'batch':23,'label':'lab'}})
  for n in (2,4):
   save(d/'g.json',graph(n));save(A/f'campaign/fixtures/fanout-{n}.json',graph(n))
   for i in range(4):
    for mode in ('sequential','concurrent'):
     rid='lab'+str(n)+mode+str(i)
     for a in (['run','resume'] if i==3 else ['run']):
      argv=[MAIN,a,'--graph','g.json','--store','reg.sqlite','--run-id',rid,'--mode',mode,'--max-concurrency',str(n),'--input','in.json']
      if i==3 and a=='run':argv+=['--checkpoint-after','2']
      r=proc(argv,d)
      r['stderr']=r['stderr'].decode()[:250];raw=r.pop('stdout')
      r.update(n=n,mode=mode,rep=i,command=a)
      try:r['response']=json.loads(raw.splitlines()[-1])
      except Exception:r['output']=raw.decode()[:150]
      log.append(r)
 save(A/'results/fanout.json',log)
 print(log[0],log[1])
if __name__=='__main__':run()
