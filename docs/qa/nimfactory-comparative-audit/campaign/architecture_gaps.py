"""Matrice éditoriale des manques produit. Les statuts sont issus de la revue, pas d'une recherche de mots-clés."""
import csv, argparse
from pathlib import Path
main='10a1b48c9404950ad531e198e226d9785a709b24'
nf='c61d726e381c71d4dfe236f7a147155abde94ab5'
p=argparse.ArgumentParser()
p.add_argument('--root',type=Path,default=Path(__file__).resolve().parents[1])
root=p.parse_args().root
rows="""
Recherche documentaire approfondie|Chercheur planifié|ABSENT|04, agents/profile_catalog:5|SDK + source externe|Deux sources contradictoires, fournir éditions, dates et incertitude
Recherche web|Tarif web_search seulement dans ce chemin|ABSENT|adapters/providers/catalog:74 et 04|Outil externe|Autoriser un domaine de fixture et citer la page exacte, interdire les autres
Navigation interactive|Profil navigateur planifié|ABSENT|04 et 07|Outil navigateur|Saisir, envoyer, observer le nouvel état et refuser un formulaire hors portée
Analyse de dépôt distant|Git local|Instantané local|annexe_versions, project/local_delivery:449 et nf2/runner:63|Connecteur Git|Remote de test en lecture seule, réf immuable, arbre sale, sous-module absent
Compréhension de documentation technique|Fragments textuels|Fichiers au contexte|project/plan_context:1028 et nf2/engine:103|SDK + outil documentaire|Relier un comportement à une ligne de la version courante, réfuter une version périmée
Indexation AST et LSP|Extraction lexicale|Éditeur GtkSourceView|context/repomap:117 et 07|Extension langage|Renommer un symbole homonyme en présence de deux portées et trouver les appelants
Analyse des dépendances|Détection de recette|Choix du profil|project/recipe:70 et nf2/buildtools:7|Extension langage|Produire graphe résolu, dépendance transitive et cycle avec référence au verrou
Secrets applicatifs|Filtre pour clés de fournisseurs|Environnement explicite|adapters/checks/check_runner:675 et nf2/runner:44|Noyau + coffre externe|Référence révocable de test, aucune valeur dans les journaux, les enfants ou les paquets
Installation et résolution|Commande hôte possible|Profils installés localement|annexe_langages|Extension langage|Construire hors réseau depuis un cache autorisé, bloquer une version modifiée
Gestion des environnements|Variables et chemins d'outils|Montages et environnement propre|adapters/checks/check_runner:657 et nf2/runner:44|Noyau + extension langage|Invalider la preuve si l'interpréteur ou l'image change
Conteneurs|ABSENT comme gestionnaire|Isolation Bubblewrap|04 et nf2/runner:45|Exécuteur externe|Même mandat sur un second exécuteur, aucune exposition du service hôte
Déploiement|Remise Git locale|Export local|annexe_versions|Connecteur externe|Déployer en cible jetable, contrôler l'identité, puis annuler après contrôle négatif
CI et livraison continue du logiciel construit|ABSENT|ABSENT|01, project/local_delivery:810 et nf2/engine:340|Connecteur CI|Déclencher sur un SHA local et rejeter le reçu d'un SHA voisin
Tests de charge|Commande possible|Sondes bornées|contracts/checks:40 et nf2/contracts:68|Outil externe|Service local, concurrence limitée, objectif p95 et erreurs observées
Analyse de performance|Durées des vérifications|Durée du run|adapters/checks/check_runner:1404 et nf2/engine:340|Outil externe|Comparer même entrée sur deux versions, distinguer temps CPU et attente
Débogage interactif|Diagnostic de vérification|Diagnostic de réparation|project/supervisor:232 et nf2/engine:267|Extension DAP|Arrêter à une ligne, suivre une valeur, reprendre sans muter le produit
Profilage|ABSENT|ABSENT|04 et 07|Outil externe|Rattacher un profil CPU et mémoire à l'empreinte du binaire
Sécurité applicative|Règles structurelles limitées|Confinement du processus|adapters/checks/check_runner:1018 et nf2/runner:45|Contrôle externe|Refuser une fixture qui accepte une requête sans autorisation
Documentation du produit construit|Écriture de fichiers et profil futur|README standard|04 et nf2/buildtools:126|Skill + contrôle hôte|Tester chaque commande du guide hors de l'arbre de construction
Migration des données métier|Tests commandables|Étapes partageant un dossier|contracts/command_cases:105 et nf2/buildtools:82|Recette métier|Migrer v1 vers v2, conserver les enregistrements, annuler après interruption
Gestion des ressources binaires|Fichier existant lu|NUL rejeté dans la réponse|annexe_langages, nf2/contracts:52|Noyau + import de ressources|Référence par empreinte, droits, contenu exact après extraction et relance
Multimodalité|Parcours projet textuel|Schémas textuels|project/plan_context:1284 et nf2/broker:41|SDK + consentement noyau|Limiter type, poids et pixels, vérifier l'association à l'obligation
Conception graphique|Studio de développement|Studio et sonde de visibilité|07|Skill et outil d'interface|Comparer état accessible avant et après interaction et redimensionnement
Architecture distribuée|Serveur Studio local|Service nfd documenté|01, 07 et architecture_lots.csv|Noyau + transport optionnel|Déconnexion, perte de bail, retour tardif et publication exclusive
Travail multi-utilisateur|Clients Studio|Plusieurs processus CLI|07 et annexe_versions V11–13|Noyau|Deux acteurs et deux brouillons, modification concurrente refusée avec motif
Permissions par utilisateur|Droits de l'agent|Droits du processus|04, nf2/store:59|Noyau + identité externe|Un lecteur ne pilote ni agent ni export, révocation vérifiée avant effet
Workflow réutilisable|Recette typée et brouillon|Workflow JSON|architecture_routes.json et 07|Noyau|Importer un workflow versionné dans deux projets avec paramètres, reproduire ses preuves
Sous-graphes|Adaptateurs hors parcours projet|Graphe plat|01, 04 et nf2/contracts:164|Noyau + nimgraph à évaluer|Isoler le budget enfant, replier le sous-plan et propager son échec
Ports de données typés|Nom et ascendance sans validation complète|ABSENT|architecture_routes.json, nf2/contracts:169|Noyau|Refuser versions incompatibles et noms ambigus indépendamment de l'ordre des nœuds
Machines à états composables|États du runtime|États des runs|runtime/journal/run_store:171 et nf2/store:60|Noyau + nimgraph à évaluer|Prouver les transitions permises et empêcher un état final sans preuve
Conditions de graphe|Graphe de recette à dépendances|Topologie à dépendances|project/typed_recipe_compile:103 et nf2/contracts:126|Noyau|Admettre deux branches conditionnelles et empêcher une branche ignorée de solder une obligation
Boucles déclaratives|Reprises de l'hôte|Réparations de l'hôte|project/pipeline_core:7884 et nf2/engine:267|Noyau|Limite de tours, progrès vérifié, budget monotone et arrêt explicite
Événements déclencheurs|Journal et messages sortants|Table events|runtime/journal/run_store:394 et nf2/store:72|Noyau + connecteur|Dédupliquer deux notifications d'une même révision avant effet
Planification différée|ABSENT comme agenda produit|ABSENT|01 et 07|Connecteur + noyau|Échéance durable, fuseau, réveil unique après redémarrage
Coordination de projets longs|Baux et reprise de projet|Epoch et reprise de mission|project/pipeline_core:7435, 07 et annexe_versions|Noyau|Reprendre à un point validé avec nouvelle version d'outil, invalider seulement les preuves touchées
Souveraineté des données|Choix de fournisseur et traces privées|Registre local et fournisseur distant fixe|04, configuration/providers:136 et nf2/store:60|Noyau|Interdire le départ de données locales classées privées, vérifier purge de toute copie
Portabilité et distribution|CLI et Studio web, remise locale|Paquet Linux amd64|01, annexe_versions et nf2/buildtools:129|Noyau + exécuteurs par plateforme|Exécuter hors atelier sur hôte vierge et refuser clairement les prérequis manquants
GitHub et revues distantes|Git de remise local|ABSENT|annexe_versions|Connecteur optionnel|Simuler proposition, refus, déplacement de pointe et publication en double
Gestion de services persistants|Contrôle par commande|Profil à durée bornée|adapters/checks/check_runner:1404 et nf2/buildtools:82|Exécuteur de service|Obtenir un port local privé, sonder HTTP, interrompre, relancer et libérer le port
Révision d'obligations|Contrat et réflexion partiels|Chaînes de plan|01, architecture_routes.json et annexe_versions V16|Noyau|Préserver identifiants et historique, exiger un consentement pour réduire une exigence
""".strip().splitlines()
table=[]
def status(s):
    if s=='ABSENT':return 'ABSENT'
    if 'planifié' in s or 'documenté' in s:return 'DOCUMENTÉ'
    return 'PARTIEL'
for i,line in enumerate(rows,1):
    label,x,y,ref,owner,probe=line.split('|')
    table.append([f'P{i:02d}',main,nf,label,status(x),x,status(y),y,ref,owner,probe])
with (root/'results/gaps.csv').open('w',newline='') as f:
    w=csv.writer(f)
    w.writerow(['id','main_sha','nimfactory2_sha','capability','main_status','main_scope','nimfactory2_status','nimfactory2_scope','evidence','proposed_owner','acceptance_probe'])
    w.writerows(table)
print(len(table))
