# 12 · Lots livrables et tests de retour arrière

main `10a1b48c9404950ad531e198e226d9785a709b24` · nimfactory2 `c61d726e381c71d4dfe236f7a147155abde94ab5`

**PROPOSÉ** · Les dix premiers changements sont ordonnés par gravité et dépendances. Les charges sont des estimations en jours d'ingénierie, revue et tests locaux compris, pour une personne connaissant Nim. Elles ne couvrent ni certification ni portage. Chaque lot doit pouvoir être désactivé sans restaurer une autorisation dangereuse. Conserver les données antérieures en lecture seule et ajouter les changements de schéma par migration réversible.

## 1 · P0 · Séparer les brouillons par projet (2–4 jours)

- **Motif et périmètre** · Contamination alpha/beta, studio_gtk.json. Aucun préalable. Dans nfstudio.nim, lier sélection, code, chemins et workflow au couple projet et version. À la commutation, sauvegarder ou demander une décision sur un brouillon non enregistré.
- **Acceptation** · Le serveur vérifie l'origine du brouillon avant toute réservation. Sur 20 alternances avec une réponse tardive, aucun marqueur d'un projet dans la demande de l'autre. Tester import, onglet masqué, fermeture et clavier.
- **Contre-épreuve et retrait** · Sélection périmée et champ import de beta dans alpha doivent bloquer sans envoi. Si persiste une confusion, désactiver la construction depuis un brouillon et maintenir la lecture.

## 2 · P0 · Sécuriser les engagements budgétaires (4–7 jours)

- **Motif et périmètre** · ledger-processes-v2, deux fois 70 sous 100. Indépendant du lot 1. Adaptateur du FileBudgetLedger puis autorité unique sur stockage transactionnel. Index unique d'effet, bail et réservation atomique, devise et instant du prix obligatoires.
- **Acceptation** · Deux puis huit processus partagent le plafond, une seule réservation de 70 sur 100. Après coupure aux frontières de la requête, la somme réglée et inconnue reste sous plafond. Réponse tardive comptée une fois. Rejouer les 429 et 503 de faults.py.
- **Retrait** · Si le rapprochement diverge, interdire les nouveaux envois et exporter la liste des inconnus. Préserver les engagements antérieurs.

## 3 · P0 · Rendre l'exécution isolée obligatoire pour le code produit (5–10 jours)

- **Motif et périmètre** · sentinels.json, fichier frère créé par main. Ports des runners, appel de compilation et de contrôle. Préalable, répertoires de travail du banc identifiés. Séparer /src, /build, /data et sortie figée. Nettoyer l'environnement à partir d'une liste positive.
- **Acceptation** · Aucune lecture du témoin ni écriture extérieure. Réseau et héritage de clé factice absents. Tests de dépendance manquante, processus enfants, nombreuses petites sorties, script de build et ressource locale en lecture seule. Définir un plafond de groupe vérifiable.
- **Retrait** · Échec de confinement ou fuite, refuser le profil d'exécution et n'autoriser que la préparation de plan.

## 4 · P0 · Une seule sémantique de vérification (4–7 jours)

- **Motif et périmètre** · V21_hang, native-recipe.json, D1_order. Après lot 3, remplacer les comparaisons héritées par un résultat typé et binaire avec origine du statut, sorties encodées et taille complète. Séparer égalité d'octets et équivalence JSON.
- **Acceptation** · Même verdict sur les voies CLI, recette et workflow, sortie 124 immédiate admissible, expiration rejetée, LF, NUL, espaces, FF, stderr et ordre de clés JSON couverts. Les 20 observations héritées doivent correspondre à l'oracle.
- **Retrait** · Si une recette change de sens, demander une migration explicite. Interdire toute rétrogradation implicite d'une exigence exacte.

## 5 · P0 · Rendre les obligations opposables au verdict (6–10 jours)

- **Motif et périmètre** · F_visible, V15, E_weak et D6_patch. Après 4, extraire une table de clauses versionnées liée au brief, distinguer exigences, hypothèses et préférences du plan. Imposer une preuve indépendante par obligation critique. Publier un candidat non qualifié uniquement comme tel.
- **Acceptation** · Aucun done pour les neuf mutants de base, fichier absent ou homonyme, duplication d'un module obligatoire et bouton inerte. Un test ajouté par le plan ne bloque pas irrévocablement une livraison correcte. Un amendement doit afficher le diff de couverture.
- **Retrait** · Tout faux succès bloque la promotion. Conserver l'état précédent et l'artefact inspectable pendant la revue.

## 6 · P0 · Lier le registre aux octets publiés (5–9 jours)

- **Motif et périmètre** · V03, V22, mode, publish_variant. Après 2 et 5, retrouver la commande avant lecture de la pointe. Canoniser les paramètres, sceller sources, modes, ressources et destination. Séparer archive préparée et publication autorisée.
- **Acceptation** · Même import réémis, mêmes octets et même reçu. Quatre processus concurrents, un seul gagnant par parent. Refuser modification du mode, index conflictuel, publication périmée, archive et reçu altérés. Rejouer une coupure de part et d'autre du renommage et un échec en destination.
- **Retrait** · Bloquer les promotions au moindre écart d'empreinte. Compenser seulement les fichiers possédés. Restaurer la branche antérieure quand son identité est inchangée.

## 7 · P1 · Réduire le plan proposé par le modèle (4–8 jours)

- **Motif et périmètre** · counter.json et E_wait. Après 5, un compilateur commun texte, recette, manuel et graphique résout profils, plafonds, chemins, questions obligatoires et références de contrôle. Aucun agent sur un nœud de vérification déterministe.
- **Acceptation** · Rejouer les deux plans capturés et les variantes, les questions partielles, l'amendement, les réponses blanches et les DAG invalides. Une action interdite reste interdite. Tous les chemins produisent la même représentation canonique pour le même mandat.
- **Retrait** · À divergence de couverture ou de permission, garder la nouvelle voie en comparaison passive et ne lancer aucune tâche incompatible.

## 8 · P1 · Installer des données de test et diagnostiquer une preuve impossible (5–9 jours)

- **Motif et périmètre** · D6_migration et D3_stock. Après 3–5, fournir des états initiaux hors arbre, des assertions sur fichiers et une séquence de relances. Calculer la validité du contrôle avant génération. Maintenir le meilleur candidat par ensemble d'obligations.
- **Acceptation** · Les quatre sources récupérées passent le jeu de migration. La version corrompue est préservée. La base SQLite persiste sans changer l'identité des sources. Un test contradictoire ne déclenche aucun nouveau code tant que ses prémisses n'ont pas changé.
- **Retrait** · Isoler tout profil qui altère une fixture ou accepte le mutant volatil. Conserver les observations et le diagnostic.

## 9 · P1 · Profils de construction et contrôles sur cible (7–14 jours)

- **Motif et périmètre** · Go, D4_http et D5_gtk. Après 4, 6 et 8. Première PR Go package et Nimble. Deuxième PR démarrage HTTP et navigateur, troisième PR interaction GTK. Décrire dépendances et runners optionnels par capacité.
- **Acceptation** · Compiler tous les modules du paquet Go, refuser plus.go vide, exécuter les tests Nimble hors de l'arbre de l'atelier. Exiger une transition au clic, une panne visible et une relance correcte. Vérifier la cible exportée sans environnement de développement.
- **Retrait** · Suspendre seulement le profil concerné si la plateforme ou l'oracle manque. Ne plus revendiquer son homologation.

## 10 · P1 · Réparer le compositeur exécutable (5–9 jours)

- **Motif et périmètre** · studio_web.json et architecture_routes.json. Après 5 et 7, rendre les positions compatibles CSP, vérifier nom et schéma des ports et contrôler les prédécesseurs de la décision sans attendre la décision elle-même. Gérer les questions sans preview.
- **Acceptation** · Créer, relier, déplacer, sauvegarder, rouvrir, publier puis terminer verify → decision. Séparer visuellement 128 nœuds, diagnostiquer le 129e. Refuser les schémas incompatibles dans les deux ordres, les cycles et deux réponses vides. Tester deux clients concurrents.
- **Retrait** · Préserver les brouillons et revenir à la consultation si l'interface et l'état durable divergent. Garder la CSP active.

## Lots suivants

| Priorité et dépendances | Changement et but | Risque, acceptation et contre-épreuve | Repli |
|---|---|---|---|
| P1 · 11 après 2, 5, 7 | Port fournisseur commun avec tarifs, SDK de session optionnel et sélection déterministe, directe ou outillée. Réutiliser les profils qualifiés | Double courtier. Rejouer le même effet sur deux clients, observer une dépense et tester une permission révoquée | Réserver la nouvelle voie à une configuration explicitement qualifiée |
| P1 · 12 après 3, 5, 11 | Sélection incrémentale par symbole, dépendances et travail en cours. Remplacer la capture complète comme entrée unique | Divulgation ou bruit. Exiger les deux modules utiles sur les trois tailles, y compris tests, blobs et other. Limiter les octets transmis | Sélection explicite de fichiers et affichage des omissions |
| P2 · 13 après 2, 6, 11, 12 | Ordonnancement concurrent, fusion des lectures et écritures et reprise sur preuves. Comparer nimgraph avec une file SQLite | Régression de déterminisme. Mesurer 2 et 4 tâches, perte d'un bail, échec central, lecture périmée et révision au milieu d'un front | File séquentielle commune et réintégration à partir des objets figés |
| P2 · 14 après 1, 6, 10 | IDE avec diff et diagnostics LSP par projet, observabilité des agents | Perte de brouillon. Une reconnexion doit rejouer les événements, jamais les commandes. Ouvrir deux projets modifiés | Vues en lecture seule |
| P3 · 15 après 11–14 | Workers distants et distribution optionnelle, identités par utilisateur et par espace | Accès interprojet et double publication. Partition réseau, expiration de droits et retour de worker périmé obligatoires | Service local, suspension du transport distant et rapprochement |

**Porte de décision proposée** · Figer un nouveau corpus jamais utilisé pour régler les prompts. À modèle identique, mesurer au minimum trois passages par strate, conserver les refus et tous les coûts. Aucun faux succès sur les mutants critiques, aucune fuite de témoin et aucune réémission inconnue. Exiger la non-régression des objectifs simples et un gain en maintenance multifichier avant de retirer main. Une non-régression ne peut pas être conclue sur les seuls 25 essais actuels.
