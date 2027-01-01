from live import *
def run():
 d=W/'bench/special_nimfactory2_openai_E_wait_1'
 assert sha(NF.read_bytes())==json.loads((A/'results/nimfactory2/native.json').read_text())['nf1']['sha256']
 run=json.loads((A/'results/nimfactory2/special_nimfactory2_openai_E_wait_1.json').read_text())['run']
 for n,prompt in enumerate(['Source en mètres. Je dois encore choisir la cible.','Cible en centimètres. Lire un entier, imprimer le résultat entier suivi de LF.']):
  id='amend_nimfactory2_'+str(n)
  path=A/f'results/nimfactory2/{id}.json'
  if path.exists():j=json.loads(path.read_text())
  else:
   led=Ledger(id,'openai');led.start();led.reserve(1400000,sha(prompt.encode()))
   r=nf(d,'amend',dict(run=run,command='answer'+str(n),prompt=prompt,budget=1200000),env={'OPENAI_API_KEY':key('openai')},timeout=420)
   j=collect2(d,r,[case('42\n','4200\n'),case('-2\n','-200\n')])
   save(path,dict(id=id,sha=SHA['nimfactory2'],mode='live',scenario='E_wait',provider='openai',prompt=prompt,**j))
   effects=j.get('effects',[])
   if j['run'] and not r['timeout']:
    led.settle(sum(e['microUSD'] for e in effects),sum(e['reserve'] for e in effects if e['state']=='unknown'),**{k:sum(e[k] for e in effects) for k in ('input','cached','output')},sends=len(effects))
   led.close()
  print(id,j['status'],j.get('oracle',{}).get('passed'),flush=True)
  if j['status']!='needs_input':break
  run=j['run']
if __name__=='__main__':run()
