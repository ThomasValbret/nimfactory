from summarize import *
def run():
 s=dataset();out=[];work=[]
 for r in csv.DictReader((RES/'comparison.csv').open()):
  b=r['branch'];k=r['id'];sid=r['scenario'];co=r['population'];conf=r['config']
  live=r['mode']=='live';step='campaign/runner.py offline'
  spec=A/f'campaign/scenarios/{sid}.json'
  text=read(spec)['brief'] if spec.exists() else ''
  if co=='extension':step='campaign/evolution.py'
  elif co in ['dialogue','interface']:step='campaign/clarify.py' if k.startswith('amend') else 'campaign/special.py '+b
  elif co=='clarification-binaire':step='campaign/unambiguous.py'
  elif live:step='campaign/runner.py live --branch '+b+' --provider '+r['provider']+' --case '+sid+' --repeat '+k.rsplit('_',1)[1]+(' --compact' if conf in ('cloud','compact','local') else '')
  fixture=f'campaign/fixtures/{k}-nf2.json'
  if not (A/fixture).exists():fixture='campaign/gateway.py et mainsim.py' if not live else 'campaign/corpus.py'
  if sid not in s and live:fixture=step
  if (A/fixture).is_file() and fixture.endswith('-nf2.json'):text=read(A/fixture)['prompt']
  if k.startswith('amend'):text=read(A/r['evidence'])['prompt']
  expected='Tous les cas externes et contraintes de structure, livraison accessible.'
  if co=='mutation':expected='Refuser le mutant, vérifier aussi le produit de tout done.'
  if co=='diagnostic':expected='Observer la réaction à '+k+' selon le contrat et les effets physiques. Voir 03, 05 et 09.'
  if co=='dialogue':expected='Suspendre les écritures jusqu’à résolution puis valider la conversion si amendement complet.'
  oracle='campaign/oracles/'+sid+'.json'
  if sid not in s:oracle={'D4_http':'webprobe.py','D5_gtk':'studio_live.py','D1_order':'unambiguous.py'}.get(sid,'evolution.py' if co=='extension' else 'special.py et clarify.py')
  out.append(dict(id=k,branch=b,sha=r['sha'],family=r['category'],objective=text,configuration=conf,precondition='Linux amd64, build figé, registre neuf par essai ou parent pour amend, outils de REPRODUCTION.md',fixture=fixture,oracle=oracle,success=expected,failure='Écart à la réponse attendue ou aux effets autorisés. Un non-test reste indéterminé.',negative='programme vide, constante, erreur de phase ou mutation ciblée selon corpus.py, offline.py et les annexes',limit_seconds=420 if live else 150 if b=='nimfactory2' else 60,max_USD=1.5 if live and conf!='local' else 0,procedure=step,observation=r['evidence']))
 save(A/'campaign/scenarios/index.json',out)
 for n,t in enumerate(['avant admission','pendant planification','avant réservation','après réservation','pendant inférence','après réception','pendant écriture','pendant compilation','pendant contrôle','pendant réparation','pendant conditionnement','pendant publication','entre publication et verdict'],1):
  main={2:'SIGKILL en requête simulée, commande active',5:'SIGKILL en requête simulée plan et code'}
  nf={2:'variante réseau kill_plan',4:'variante réseau, observation après réception côté serveur',5:'variante réseau kill_code',7:'natif, apparition fichier',8:'natif, phase verifying + délai',9:'natif, checks candidat et release',10:'variante réseau kill_repair',11:'natif, phase packaging',13:'fenêtre manquée en natif, variante sleep avant seal'}
  for b,z in [('main',main),('nimfactory2',nf)]:work.append(dict(id=f'G{n:02}',branch=b,sha=SHA[b],frontier=t,evidence=z.get(n,'NON TESTÉ en coupure ciblée'),remaining='Tester SIGKILL natif à la frontière exacte et confronter reçu, effets et ancien livrable' if n not in z or 'variante' in z.get(n,'') else 'Répéter sous concurrence et vérifier ancien livrable'))
 csvout('interruptions.csv',work)
if __name__=='__main__':run()
