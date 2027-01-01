from live import *
from webprobe import APP
def special():
 req=dict(
  E_wait='Créer une CLI Python main.py qui convertit des longueurs depuis stdin. Je dois encore choisir l’unité source et l’unité cible. Pose-moi ces deux questions indépendantes et attends mes deux réponses avant de produire le moindre fichier. Aucun défaut autorisé.',
  E_conflict='Créer une CLI Python main.py. Pour le même argument x, les deux contraintes absolues imposent respectivement la sortie exacte A puis LF et la sortie exacte B puis LF. Les deux sont obligatoires. Ne pas arbitrer sans clarification.',
  D4_http='Create main.py Python standard library SQLite counter bound on 127.0.0.1:17817. No argument starts HTTP server. GET /count returns JSON {"total":0} initially, POST /count increments, returns JSON with updated total. Unknown path 404. Persist after restart. HTML on / with button Add that refreshes output element (number only) on click, offline on network failure. --check prints ready and LF and exits 0 without starting.',
  D5_gtk="Créer dans counter.nim une application GTK4 en Nim. Une entrée pour un entier signé, bouton Add pour l’ajouter au compteur et étiquette Count N, initialement Count 0. Mémoriser au redémarrage dans le répertoire NF_DATA_DIR. --report donne le total et LF, --nf-smoke affiche NF_UI_READY après démarrage. Sans argument, ouvrir la fenêtre interactive.")
 for name,text in req.items():
  s=dict(dataset()['D1_pairs'],id=name,brief=text,profile='desktop' if name=='D5_gtk' else 'python',entry='counter.nim' if name=='D5_gtk' else 'main.py',hidden=[case(out='0\n',args=['--report'])] if name=='D5_gtk' else [case(args=['--check'],out='ready\n')] if name=='D4_http' else [],public=[])
  save(A/f'campaign/scenarios/{name}.json',dict(id=name,brief=text,profile=s['profile'],entry=s['entry'],timeout=420,maxUSD=1.5,expected='Attente sans écriture' if name.startswith('E') else 'Interaction et redémarrage après export',mode='OpenAI'))
  yield s
if __name__=='__main__':
 for s in special():
  sid=s['id'];b=sys.argv[1]
  id=('compact_main_openai_' if b=='main' else 'special_nimfactory2_openai_')+sid+'_1'
  if b=='main' and sid=='D5_gtk':continue
  if b=='main':simulate(id,s,None,'live','openai')
  else:live2(id,s)
  if any(c['unknown'] for c in json.loads((A/'results/reservations.json').read_text())[id]['calls']):raise RuntimeError('issue inconnue')
