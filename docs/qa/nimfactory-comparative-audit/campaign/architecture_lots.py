"""Croisement argumenté, validé par lecture du code. Exige les 42 fiches d'origine."""
import argparse, csv
from pathlib import Path
p=argparse.ArgumentParser()
p.add_argument('--root',type=Path,default=Path('/tmp/nfc27'))
p.add_argument('--out',type=Path,default=Path(__file__).resolve().parents[1]/'results')
a=p.parse_args()
sha='c61d726e381c71d4dfe236f7a147155abde94ab5'
rows="""00A|Partiel|nf2/contracts:47|Décodage des champs des plans, aucune enveloppe commune nf.command/1 ni identité canonique des workflows. V14
00B|Partiel|nf2/store:96|Admission transactionnelle par couple projet et commande. Parent implicite et répétition de l’import à corriger. V03 et V18
00C|Partiel|nf2/store:117|Epoch et réservation unknown. Pas d’états réservée puis émise distincts, verrou de processus sans renouvellement par travail.
01A|Partiel|nf:54|CLI JSON, plafond nul et reprise. Le refus concurrent est explicite et ne restitue pas de reçu tant que le run est actif. V13
01B|Partiel|nf2/buildtools:7|Commande par profil et confinement. Compilation réelle mais aucune empreinte individuelle du compilateur jointe au reçu.
01C|Partiel|nf2/engine:267|Boucle candidat, correction et réexécution après extraction. Un statut d’expiration passe comme code de retour demandé. V21
02A|Partiel|nf2/contracts:156|Liste de textes sans origines ni citations. Champ question unique, chaîne vide admise comme obligation. V16 et V17
02B|Partiel|nf2/contracts:126|Topologie, cycles, collisions de chemins et profil. Aucun port de données typé ni relation obligatoire entre contrôle et exigence. V15
02C|Absent|nf:57|L’amendement lance une nouvelle mission, sans expansion locale de sous-graphe ni empreinte sémantique du plan.
03A|Partiel|nf2/broker:33|Appel HTTP structuré avec réservation et rapprochement, hors SDK, un modèle. Pas de correspondance avec identifiant fournisseur physique persisté.
03B|Partiel|nf2/runner:62|Instantané trié de fichiers. Pas de recherche H07, projection de fragments ou invalidation sélective.
03C|Absent|nf2/engine:37|Jobs de génération de fichiers, sans session outillée ni profils SDK homologués.
04A|Absent|nf2/contracts:30|Profils codés directement, sans catalogue de supports résolu ni fichier de verrou.
04B|Absent|nf2/engine:24|Instructions de génération de sources au modèle. Aucune expansion déterministe de recette Nim sur paramètres validés.
04C|Partiel|nf2/buildtools:61|Une règle ciblée sur un diagnostic Nim. Les autres erreurs se présentent en texte limité à 6000 octets.
05A|Partiel|nf2/store:163|Preuves générées obligatoires mais couverture non exigée et preuves indépendantes éventuellement vides. V15 et V21
05B|Partiel|nf2/contracts:95|Normalisation des séquences identiques et revue du plan par le même modèle en ligne. Les exemples sont visibles.
05C|Partiel|nf2/engine:267|Jusqu’à trois réparations, rejet du même arbre, retour au meilleur nombre de contrôles échoués. Sans comparaison lexicographique H10.
06A|Partiel|nf2/engine:223|Deux travaux prêts selon les dépendances. Aucun calcul du gain ni des ensembles de lectures. Rejeu séquentiel.
06B|Partiel|nf2/engine:235|Source commune et intégration séquentielle sans rapprochement des lectures. Une seule promotion sur quatre demandes de même parent. V11
06C|Partiel|nf2/engine:112|Reconstruction à partir des entrées et réponses déjà persistées, sans journal complet des étapes de publication.
07A|Partiel|nf2/gtk:1|Liaison native de Studio. Sa présence ne garantit pas la gestion du cycle de vie des fenêtres produites.
07B|Absent|nf2/engine:24|Aucune recette de dépôt et de migrations versionnées. SQLite du registre est indépendant du stockage de l’application.
07C|Partiel|nf2/buildtools:105|Sonde X11 de visibilité et revue facultative du code, sans automatisation des interactions métier par le moteur.
08A|Absent|nf2/buildtools:38|Affichage de test isolé, sans service d’aperçu persistant ni tunnel utilisateur.
08B|Partiel|nf2/buildtools:115|Paquet et extraction, manifeste des fichiers et essai local. Pas d’image indépendante Debian 13 ni d’inventaire ABI complet.
08C|Partiel|nf2/engine:378|Contrôle de l’archive, répertoire temporaire puis renommage conditionnel. Pas de protocole de transfert reprenable. V04, V05 et V09
09A|Absent|nf:47|Ouverture directe du registre local sans service nfd ni canal SSH applicatif.
09B|Partiel|nf2/store:134|Plafond partagé par registre, projets simultanés possibles. Pas d’allocation de temps de service H06. V12
09C|Absent|nf2/store:48|Initialisation WAL, aucun gestionnaire de sauvegarde cohérente des archives et du registre.
10A|Partiel|nfstudio:67|Sélection par mission et interrogation périodique du registre. Pas de resynchronisation depuis un serveur distant.
10B|Partiel|nfstudio:204|GtkSourceView et brouillon de livraison. Pas de serveur de langage, vérification de révision ou fusion à trois entrées.
10C|Partiel|nfstudio:121|Lancement de build et amendement par CLI sans les modes expliquer, proposer et appliquer une sélection.
11A|Partiel|nfstudio:88|Liste dessinée dans Cairo avec liens, sans calcul de rangs ou zoom.
11B|Partiel|nfstudio:138|Même décodeur que la CLI pour le JSON du plan. Pas de commande autonome de publication avec parent de workflow attendu.
11C|Partiel|nfstudio:159|Pause, annulation et reprise par mission. Aucune réaffectation d’un agent sur travail en cours.
12A|Partiel|nf2/contracts:30|Cinq profils, sélection explicite ou déléguée au plan. Sans détection déterministe des racines multiples.
12B|Partiel|nf2/buildtools:19|Python, JS et Go sur une entrée. Pas de profil TS, ni d’installation verrouillée.
12C|Absent|nf2/buildtools:11|Pas de voie de compilation Rust, PHP, Java, C#, C/C++ ou SQL autonome.
13A|Absent|nf:4|Pas de comparateur apparié en production. Les scripts de qualification du projet sont séparés du produit.
13B|Partiel|nf:92|Somme des envois déclarés, usages et réserves au niveau du registre. Aucun dénominateur de réussites réelles ni allocation complète.
13C|Absent|nf:4|Pas de commande de promotion reposant sur les résultats de transfert indépendants."""
repo=a.root/'nimfactory2'
out=[]
for line in rows.splitlines():
    unit,status,ref,note=line.split('|')
    path=repo/f'docs/architecture/work-packages/{unit}.md'
    name=path.read_text().splitlines()[0].split(' · ')[1]
    src,no=ref.split(':')
    assert len((repo/f'src/{src}.nim').read_text().splitlines())>=int(no)
    out.append(dict(candidate='nimfactory2',sha=sha,lot=unit,name=name,state=status,level='ABSENT' if status=='Absent' else 'VÉRIFIÉ DANS LE CODE',source=f'src/{src}.nim:{no}',gap=note))
assert len(set(d['lot'] for d in out))==42
with (a.out/'architecture_lots.csv').open('w',newline='') as f:
    w=csv.DictWriter(f,fieldnames=out[0])
    w.writeheader()
    w.writerows(out)
print(len(out),sum(d['state']=='Partiel' for d in out))
