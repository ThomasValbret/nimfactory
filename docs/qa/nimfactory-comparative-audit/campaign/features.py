from summarize import *

# L = live. O = essai local. F = anomalie reproduite. C = inspecté. A = absent du parcours. N = à qualifier. B = bloqué. D = documenté. U = non raccordé.
labels=dict(L='Conditions réelles',O='Hors ligne',F='Défaillance reproduite',C='Accessible, non qualifié',A='Absent du parcours inspecté',N='Non testé',B='Impossible sur ce banc',D='Décrit seulement',U='Implémenté hors parcours')
matrix="""A|CLI projet et exécution|L|L|comparison.csv
A|API de commandes commune à Studio|O|C|rapports 01,07 et studio_web.json
A|Serveur HTTP pour client distant|C|A|rapport 07
B|Construction Linux CLI Studio|O|O|evidence/builds
B|Construction Windows ou macOS|B|B|environment.json
B|Programme compilé portable sur autre distribution|N|N|environment.json
C|Réponse simulée réseau paramétrable en production|O|A|gateway.py, nf2/broker:56
C|Rejeu plan et code intégral par option CLI|A|O|offline.py, F_visible
D|Arguments, LF, Unicode, code 2|L|L|per_scenario.csv D1_pairs (compact)
D|Octets en sortie non UTF-8 dans le plan LLM|C|F|D1_order, nf2/broker:19
D|SQLite et relance du programme|F|L|D3_stock, structure.json
D|Import et export de tâches sur fichier corrompu|F|F|D3_tasks, comparaison live
D|Go multifichier avec fonction dans plus.go|F|F|D2_go, structure.json
D|Package Python et fonction importée|L|L|D2_python, structure.json
D|Node multifichier|L|L|D2_node, structure.json
D|CLI et bibliothèque Nim plus tests présents|F|L|D2_nim, structure.json
D|Amendement de la CLI et du module sans duplication|L|F|D6_patch, 2/3 divergences NF2
D|Import de 64 fichiers et mandat sur un seul module|F|L|D6_repo, evolution.json
D|Migration de données persistantes|F|F|D6_migration, salvage.json
D|HTTP base et navigateur avec gestion hors ligne|F|F|web_live.json
D|GTK natif avec clic et relance du livrable|N|L|studio_live.json
E|Demande contradictoire bloquée avec clarification|F|L|E_conflict
E|Deux réponses dont une partielle avant travail|F|L|E_wait, amend_nimfactory2
E|Questions facultatives d'architecture structurées|O|A|E_optional, nf2/contracts:156
E|DAG cyclique et dépendances absentes rejetés|O|O|E_cycle, E_missing
E|Sous-plans en groupes nommés|O|A|E_hierarchy
E|Recette typée, validation des ports|F|A|architecture_routes.json
E|Graphe manuel soumis à validation|O|O|architecture_routes.json, E_manual
E|Révision sans perte de toutes les obligations textuelles|F|F|E_weak
E|Plan excessivement fragmenté|C|O|E_fragmented, nf2/contracts:164
E|Boucle de révision globale après échec d’exécution|L|A|compact_main_openai_D3_stock_1, nf2/engine:262
F|Détection du décalage d'un octet|O|O|F_byte
F|Détection du surapprentissage sans cas externe|F|F|F_visible
F|Détection après cas explicite supplémentaire|O|O|F_explicit
F|Contrôle après extraction archive|A|O|versions_nf2.json, nf2/engine:339
F|Contrôle après remise locale Git|O|A|versions_main.json
F|Contrôle sémantique JSON|C|A|contracts/command_cases:40, nf2/buildtools:93
F|Mutation systématique des programmes|A|A|banc externe, rapports 01 et 03
F|Preuve graphique interactive native par le moteur|A|A|studio_product.json
F|Séparation du timeout et du code 124|N|F|versions_boundaries.json
G|Reprise de checkpoint de graphe déterministe|O|A|fanout.json
G|Récupération de réponse LLM réglée|C|O|nimfactory2_network.json, variante
G|Reprise du même identifiant après arrêt brutal|F|O|cuts.json, limites par stade
G|Arrêt sur répétition du même candidat|O|O|F_syntax, F_byte
G|Réparation après syntaxe et logique|C|O|G_logic, G_syntax
G|Coupure avec coût inconnu réel|N|N|pas de perte provoquée sur compte réel
G|Gestion simultanée de réservations interprocessus|F|C|main/native/ledger-processes-v2, nf2/store:134
G|HTTP 429 et 503 simulés|O|B|G_429, G_503, NF2 par variante seulement
H|Profils versionnés et limites individuelles|O|A|04 et counter.json
H|Sélection par rôle de modèles différents|O|A|04 et main/native/test_role_routing
H|Boucle ReAct outillée|L|A|traces compact_main, rapport 04
H|Contrôle des outils et révocation dynamique|C|A|rapport 04, limites de révocation non testées
H|Instructions locales hiérarchiques|O|A|main-instructions.log, rapport 04
H|Skills et préconditions|L|A|live_main_openai_D6_patch_3
H|Création dynamique de sous-agents arbitraires|A|A|rapport 04
H|MCP dans le chemin de production|A|A|rapport 04
H|Réutilisation de la mémoire sous contrôle|C|C|rapport 04 et nf2/engine:143
H|Réduction du contexte par fichier|O|A|main/native/context-*, scale_nf2.json
I|Travail simultané de quatre nœuds de calcul|O|A|fanout.json, nf2/engine:222-246
I|Front de deux codeurs sur requêtes simulées|N|C|nimfactory2_network.json, variante
I|Intégration concurrente de deux auteurs du même fichier|N|A|E_ordered, rapport 01
I|Échec indépendant et poursuite d'autres branches de code|N|N|reste à qualifier
I|Concurrence de plusieurs projets|C|O|versions_nf2.json V12
I|Sélection de contexte pertinente sur 10 000 fichiers|F|F|rapport 04, scale_nf2.json
J|Isolation physique par défaut des contrôles|F|O|sentinels.json
J|Isolation complète de chaque phase y compris le build|N|C|rapport 05
J|Validation logique des chemins|O|O|E_outside, E_parent
J|Rejet des liens symboliques importés|N|O|sentinels.json
J|Filtrage du réseau général garanti pour la mission|N|N|rapport 05
J|Absence de pollution de brouillon interprojet|N|F|studio_gtk.json
J|Limitation de la sortie volumineuse|C|O|E_overflow
K|Import dépôt local|O|O|versions_main, versions_nf2
K|Commit dans un worktree préparé|O|A|annexe_versions
K|Revert et résolution automatique Git|A|A|versions_git.json, témoins externes
K|Publication GitHub native de bout en bout|A|A|annexe_versions et rapport 08
K|Rollback local Git|O|A|versions_git.json
K|Refus de destination existante et archive altérée|N|O|versions_nf2.json
K|Amendement de version publiée|C|O|versions_nf2 V06, V07
K|Idempotence stricte d'un import|N|F|versions_nf2 V03
K|Rejet d'un parent devenu périmé|O|O|annexe_versions
M|Journal et reçus par projet|O|O|evidence/receipts, main, nimfactory2
M|Tokenisation réelle et compte fournisseur|L|L|costs.csv, NF2 OpenAI uniquement
M|Identité stable de livraison, y compris preuve externe|F|F|annexe_versions
M|Trace physique complète de tous les appels|N|A|rapport 06
M|API de métadonnées et sélection de fournisseur|O|A|rapport 01 et providers.json
M|OpenAI chat completions|L|L|costs.csv
M|Ollama Cloud|L|A|costs.csv cloud
M|Ollama local|B|A|compact_main_local_D1_pairs_1, expiration
M|Endpoint compatible paramétrable|O|A|gateway.py
M|Modèle de raisonnement et JSON contraint|C|L|nf2/broker:41, traces
M|Contexte supérieur à 100k tokens entrée|N|N|limites de corps, aucun essai live massif"""
def run():
 rows=[]
 def add(id,title,b,status,evidence,detail=''):
  rows.append(dict(id=id,feature=title,branch=b,sha=SHA[b],status=status,scope=detail,evidence=evidence))
 for i,line in enumerate(matrix.splitlines()):
  fam,title,a,b,ref=line.split('|')
  for key,status in zip(SHA,[a,b]):add(fam+str(i+1).zfill(3),title,key,labels[status],ref)
 for i,r in enumerate(csv.DictReader((RES/'studio_features.csv').open())):
  add('L-'+str(i//2+1).zfill(2),r['fonction'],r['branche'],r['niveau'],r['journal'],r['portee_ou_reference'])
 for r in csv.DictReader((RES/'gaps.csv').open()):
  for key in SHA:add(r['id'],r['capability'],key,r[key+'_status'],r['evidence'],r[key+'_scope'])
 csvout('features.csv',rows)
if __name__=='__main__':run()
