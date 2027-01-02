# C01 · Isolation des projets et des brouillons

Reçu du 2 janvier 2027 · Linux x86-64 · [Matrice avant/après](c01/results.json) · [Journaux](c01/)

## Point de départ et reproduction

| Référence | Commit |
|---|---|
| `nimfactory2` et départ de `nimfactory-convergence` | `c61d726e381c71d4dfe236f7a147155abde94ab5` |
| `main`, témoin historique en lecture seule | `10a1b48c9404950ad531e198e226d9785a709b24` |
| Audit en lecture seule | `311450097200006a0f190475d385c8b6fae37551` |
| Premier test rouge, sources produit intactes | `32fb42d0f8252579f658f801607a5269131b4b84` |
| Correctif C01 | `c848d1ef6139f8e7c4806cf731c14d0951f3ad0b` |
| Première suite intégrée | `ed45ec45f9e49d769b7842e33fb115a5c85427d3` |
| Complément de récupération au-delà de 200 missions | `65cb6d7800ebfc93b7d20111436c2c0b63a2a2e7` |
| Code et tests de qualification finale | `29041b318414cca19d4a0aee8d24d33e78a5399f` |

La branche `feat/convergence-c01-project-isolation` descend uniquement de NF2. Les deux branches de convergence étaient absentes au départ. Le [scénario L-gtk](https://github.com/ThomasValbret/nimfactory/blob/311450097200006a0f190475d385c8b6fae37551/docs/qa/nimfactory-comparative-audit/campaign/studio_gtk.py), son lanceur `campaign/studio.sh`, le journal `results/studio_gtk.json`, le chapitre 07, les contrats du chapitre 11 et le lot 1 du chapitre 12 ont guidé le témoin. Seules les primitives de conduite AT-SPI/X11 et de démarrage du bureau sont adaptées. Leurs fixtures et leurs verdicts ne sont pas importés.

**Avant** · Deux vraies livraisons en rejeu contiennent le même fichier app.py. Le pilote édite beta, enregistre son code marqué, prépare sa demande et son plan, choisit alpha puis impose une demande propre à alpha. La commande aboutit. En lecture seule, le pilote retrouve `C01_BETA_ONLY_9fc27a` dans `runs.request.base` de la nouvelle mission alpha. Le test quitte avec 1 sur cette assertion. Le même défaut a été reproduit avant la modification, puis avec le pilote définitif. Aucun appel de fournisseur. Il s'agit d'une contamination locale.

**Cause** · Dans la référence, `src/nfstudio.nim` changeait la mission dans selection et rechargeait le plan dans selectCurrent. saveFile avait laissé un chemin de beta dans le champ partagé. start le convertissait en argument d'import. Le gel de la demande en prenait un instantané sans connaître sa provenance. Le contrôle de draftedRun protégeait seulement l'écriture. Le suivi du processus pouvait également imposer une sélection après un changement manuel.

**Après** · Le même test exige une mission alpha terminée, la base exacte non modifiée, le texte propre à alpha, un workflow nul et l'absence du marqueur dans toute la demande. Le cas réciproque lance un plan beta valide et vérifie que le marqueur enregistré entre bien dans la demande de beta tandis que la dernière édition non enregistrée reste récupérable à part. Les scripts lisent SQLite indépendamment des messages de la fenêtre.

## Choix et invariants

| Choix | Changement normal | Commande périmée ou reprise |
|---|---|---|
| Effacer les champs à chaque sélection | Masque le cas visible et risque de perdre le texte non enregistré | Une ancienne référence passée à la CLI reste admissible. Aucune récupération après fermeture |
| Conserver un état par propriétaire et vérifier l'admission | Sauvegarde puis restaure l'ensemble des champs sur changement ou fermeture normale | La référence porte la révision. Si le propriétaire ou la révision diffère, refus avant lecture du contenu. Coût supplémentaire d'une ligne SQLite par contexte enregistré |

- **Identité** · Le fichier de contrôle de l'espace, le projet, la mission sélectionnée (ou création sans mission), l'identifiant aléatoire du brouillon et sa révision forment l'identité. Le sélecteur et le registre font foi. Le champ projet sert à demander explicitement un nouveau contexte via **Nouveau**. Le modifier seul bloque les huit actions testées.
- **Édition** · La table additive `studio_drafts_v1` conserve le fichier saisi, le fichier réellement ouvert, le tampon de code, les modifications enregistrées, le plan, les extrémités d'un lien, la demande, le budget, l'import et l'export. Le sélecteur conserve les versions avec brouillon même au-delà des 200 dernières missions. Le changement de contexte réinitialise aussi l'historique d'annulation GTK. Une écriture concurrente refusée conserve l'éditeur et la sélection. Seuls le registre, le binaire, la fenêtre, l'onglet visible et le suivi de l'unique processus enfant sont communs. Les traces et la progression viennent de la mission consultée.
- **Construction** · Studio passe au même nf un identifiant de brouillon, une révision et la mission sélectionnée. L'édition manuelle d'un chemin ne donne aucun droit sur un autre brouillon. La lecture SQL du corps exige la concordance du projet, de la mission, de l'identifiant et de la révision. Le moteur vérifie la pointe avant lecture et recontrôle la révision et la pointe dans la transaction d'admission. La demande figée contient la provenance additive `studioDraft` et les données de travail nécessaires. Le moteur de reprise consomme toujours la demande figée. Le code non enregistré n'est jamais substitué à la dernière sauvegarde.
- **Sources** · Un identifiant `draft:…` désigne des modifications de fichiers existants de cette livraison. Le contenu publié reste en lecture seule. La construction applique les modifications dans l'instantané en mémoire. L'amendement conserve sa sémantique historique de reprise de la mission et de sa base publiée. Le plan modifiable ne sert que pour **Exécuter le plan**.
- **Imports** · Le répertoire externe explicitement choisi reste visible. Les chemins internes réservés, y compris les anciens brouillons et plans sans provenance, les alias résolus et les fichiers internes rencontrés dans un import plus large, sont refusés. La CLI diffère aussi la lecture de `--prompt-file` jusqu'au contrôle. Le répertoire publié exact du parent courant est admis. Pour récupérer les anciens fichiers, les inspecter et copier les seuls fichiers voulus dans un dossier externe, ou relire et saisir explicitement le plan. Aucun renommage ou effacement des anciens dossiers.
- **Commandes tardives** · Le couple projet et commande identifie la mission créée. Une génération de sélection invalide le suivi automatique même en revenant sur le premier projet. Un résultat tardif peut libérer le processus de la fenêtre. Il ne doit ni déplacer la sélection ni remplacer le statut du projet consulté. Pause, reprise, annulation et export sont liés à une mission précise. Un rafraîchissement ne soumet aucune commande.

## Refaire la qualification

Depuis la branche de travail, utiliser un répertoire temporaire privé et les prérequis du [README](../../README.md). La version de Nim exigée est 2.4 ou ultérieure. Les commandes suivantes utilisent la distribution locale 2.4.2. Le test de référence attend le défaut précis. Un autre échec invalide la reproduction.

```bash
set -eu
umask 077
lab=$(mktemp -d)
mkdir "$lab/base" "$lab/home"
git archive c61d726e381c71d4dfe236f7a147155abde94ab5 | tar -xf - -C "$lab/base"
testenv=(env -i HOME="$lab/home" PATH=/opt/nim-2.4.2/bin:/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 TZ=UTC)
(
  cd "$lab/base"
  mkdir build
  "${testenv[@]}" nim c -d:release -d:ssl --hints:off -o:build/nf src/nf.nim
  "${testenv[@]}" nim c -d:release --hints:off -o:build/nfstudio src/nfstudio.nim
)
rc=0
"${testenv[@]}" bash tests/c01_gtk.sh "$lab/base/build" witness >"$lab/red.log" 2>&1 || rc=$?
test "$rc" = 1
grep 'beta_in_alpha_base": true' "$lab/red.log"
grep 'AssertionError: Le brouillon beta' "$lab/red.log"
"${testenv[@]}" bash tests/test.sh
sha256sum "$lab/base"/build/{nf,nfstudio} build/{nf,nfstudio}
```

Le pilote configure seulement le chemin `NF2_BINARY` d'un lanceur privé. Il ajoute `--replay` à build et, pour le cas tardif seulement, attend un signal du test avant d'exécuter le binaire. Les commandes, le registre, la vérification sous Bubblewrap et les exports sont ceux de NF2. Les tests de rejet attendent le code 2 et un diagnostic de provenance ou de chemin interne, un nombre inchangé de missions et d'événements et zéro effet. Les corps JSON volontairement illisibles et le témoin inotify avec lecture positive de contrôle permettent de distinguer rejet précoce et échec tardif. Le test ne mesure pas un trafic TLS.

Le job `c01-gtk` s'exécute sur PR vers `nimfactory-convergence`. Il conserve Bubblewrap et échoue en l'absence des prérequis graphiques. La version et l'empreinte de l'archive Nim reprennent `scripts/ci_setup_nim.sh` de main au SHA ci-dessus. Les essais de CI et le suivi de la dernière révision figurent en fin de reçu.

## Portée et limites

Les tests s'exécutent sur Linux avec des projets synthétiques. Aucun coffre consulté, aucun secret requis, zéro réservation et zéro envoi fournisseur, **0 USD**. Il n'y a pas d'inférence réelle ni de test d'interprétation de la demande par modèle.

La sauvegarde automatique intervient au changement et à la fermeture normale. Un arrêt brutal peut perdre les dernières frappes. Les anciennes demandes déjà figées ne sont pas réécrites ou automatiquement assainies. Examiner les anciennes demandes douteuses avant de les reprendre. La confiance porte sur l'intégrité de la base locale et du système de fichiers de l'opérateur. Ce lot ne protège pas contre un acteur qui les falsifie ou change simultanément un montage. Il ne propose ni transfert interprojet automatique ni fusion de conflits d'édition. En cas de conflit, conserver une copie manuelle avant de fermer.

Les autres P0 restent ouverts, notamment l'autorité budgétaire concurrente, le code 124 face à une expiration, la couverture de toutes les obligations et des fichiers obligatoires, l'identité de publication et l'idempotence générale. Aucun changement de courtier, de fournisseur, de SDK, de stratégie d'inférence ou de politique système. En cas de retrait, conserver la table et les données, suspendre les constructions Studio sensibles et utiliser les commandes CLI contrôlées. L'ancien Studio ignore ces lignes et conserve le défaut initial.

## Résultats locaux figés

| Contrôle | Observation | Verdict |
|---|---|---|
| Référence intacte, puis nouveau passage sans réseau | [Le marqueur passe dans alpha](c01/reference-offline.log), rc 1, zéro effet | Défaut reproduit |
| Première suite intégrée, `bash tests/test.sh` | [Trois contrôles natifs et 18 contrôles C01](c01/suite2.log), rc 0 | Réussi |
| Extraction vierge, `nimble --offline --useSystemNim test` | [Même série](c01/nimble.log), rc 0 | Réussi, Nimble a téléchargé son index public malgré l'option |
| Autre extraction vierge, répertoire personnel vide, `unshare --net -- bash tests/test.sh` | [Mêmes contrôles sans réseau externe](c01/offline.log), rc 0 | Réussi |
| PATH réduit à dirname pour le pilote graphique | [xvfb-run absent](c01/missing.log), rc 1 | Blocage correctement signalé |

Les [versions](c01/environment.log), les [observations par identifiant et empreintes des binaires](c01/results.json) accompagnent les extraits de journaux. Les chemins de compilation changent entre les extractions. Les empreintes ne sont pas identiques entre ces racines. Aucune reproductibilité binaire entre répertoires n'est revendiquée. Les traces synthétiques conservent les codes de sortie, assertions et marqueurs du banc. Les messages de bureau ont été omis, dont les avertissements Mesa DRI3, dconf et le message de fermeture du bus. La ligne « Destination déjà occupée » est la contre-épreuve d'export. Le refus de l'ancienne version et les faux corps illisibles sont contrôlés par le pilote CLI. Les suites natives du registre utilisent leurs propres unités budgétaires factices.

Une première version du pilote CLI lisait stderr pour tous les retours non nuls. Le code 3 de la question attendue fournit son JSON sur stdout. Le pilote corrigé garde stderr pour les refus de code 2 et vérifie le contenu de la réponse à la question. Les assertions d'isolation n'ont pas changé.

### Retour de CI

Le [premier essai GitHub sur Ubuntu 24.04](https://github.com/ThomasValbret/nimfactory/actions/runs/53233412409) a échoué à la première compilation isolée de la suite native. Le diagnostic initial est `bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted`. L'erreur de rejeu en fin de parcours est secondaire. Les interactions graphiques n'ont pas été atteintes sur cet essai. La CI teste désormais la création des espaces de noms avec Bubblewrap avant la compilation sur l'image Ubuntu 22.04. Aucune modification du noyau, du profil de sécurité ou des protections de NF2. Cette image est transitoire et devra être remplacée par une image compatible avant son [retrait annoncé](https://github.com/actions/runner-images/blob/main/images/ubuntu/Ubuntu2204-Readme.md). L'état de la dernière exécution figure dans les vérifications de la PR.

Le [deuxième essai sur Ubuntu 22.04](https://github.com/ThomasValbret/nimfactory/actions/runs/53233588647) a passé Bubblewrap, les trois contrôles natifs, le modèle et la CLI. Le pilote de bureau a expiré à la relecture du chemin app.py. Cette panne précède l'oracle de contamination. GTK 4.6 borne à zéro la fin négative d'une lecture AT-SPI de GtkEditable et expose les pages masquées. Le pilote demande désormais la longueur exacte et vérifie que le plan a le focus et le titre attendu avant saisie. Les assertions sur la demande SQLite sont inchangées.

### Dernière qualification locale

Les binaires du dernier contrôle local et les codes de sortie sont référencés sous `final` dans results.json. Les trois contrôles natifs et les **19 contrôles C01** incluent désormais C01-M03. Ce test reproduit la limite de visibilité de la liste de 200 missions avec deux projets et vérifie le maintien de la version éditée après 201 nouvelles missions. Les deux tests d'interface ci-dessous utilisent les mêmes exécutables et le même pilote. Les contrôles fonctionnels utilisent des données synthétiques sans accès au réseau externe.

| Bibliothèques | Témoin NF2 intact | Révision corrigée |
|---|---|---|
| GTK 4.24.1, GtkSourceView 5.22.0 | [Contamination, rc 1](c01/final-red-current.log) | [Suite intégrale, rc 0](c01/final-suite.log) |
| GTK 4.6.9, GtkSourceView 5.4.0 | [Contamination, rc 1](c01/final-red-old.log) | [11 contrôles GTK, rc 0](c01/final-jammy.log) |

Pour le deuxième essai local, les bibliothèques Ubuntu 22.04 et leurs dépendances de compatibilité ont été extraites dans un répertoire temporaire après contrôle des SHA-256 des paquets. Seule la copie temporaire du lanceur ajoute les chemins de bibliothèques à LD_LIBRARY_PATH dans l'environnement filtré. Cette combinaison locale avec la GLib du serveur émet des diagnostics de finalisation de GtkImage à la fermeture. Le Studio quitte avec 0 et les tests de réouverture passent. La CI utilise directement les paquets de la machine virtuelle Ubuntu 22.04. Aucune bibliothèque système du serveur n'a été remplacée. Voir la [PR en brouillon](https://github.com/ThomasValbret/nimfactory/pull/129) pour le résultat distant du dernier commit.

## Complément C01-Q · Conflit de révision et historique clavier

La revue porte sur [`9f50869d369b4e55e6406273421fdb6d76bf5b28`](https://github.com/ThomasValbret/nimfactory/commit/9f50869d369b4e55e6406273421fdb6d76bf5b28), dont la [CI initiale](https://github.com/ThomasValbret/nimfactory/actions/runs/53234430952) a réussi. Le [pilote C01-Q](../../tests/c01_q.py) et son raccordement sont figés au commit `4b92767f2c8bfb99978cebe88fe84d70e629ec15`. **Aucun changement produit.** L'arbre Git `src` reste `ec5ad41e62acfe555fcc66541e57ea763bcf25d2`. Les empreintes des deux exécutables locaux coïncident avec la rubrique `binaries_sha256.final` de la [matrice](c01/results.json). Les preuves précédentes restent attachées à leurs propres révisions.

### Q01 · Deux fenêtres et un seul brouillon

Le pilote construit beta puis alpha en rejeu. Une première fermeture normale conserve le contexte initial d'alpha à la révision 1 sans modification enregistrée. Deux processus Studio ouvrent ensuite la même mission et le même fichier avant la première sauvegarde manuelle. Le pilote associe à chaque PID son cadre AT-SPI et sa fenêtre X11 par `_NET_WM_PID`, puis vérifie la fenêtre qui reçoit le clavier. Le libellé de GtkCellView est inaccessible à AT-SPI sur les bureaux étudiés. Le pilote compare donc la zone rendue du sélecteur dans chaque fenêtre à la référence alpha, puis exige une différence lors d'une vraie sélection beta après la résolution du conflit. Aucune capture n'est conservée.

| Contrôle | Attente | Observation sur les deux versions de GTK |
|---|---|---|
| Q01.a | Seule la sauvegarde de A fait avancer la révision | Les deux fenêtres ont des PID et des identifiants X11 distincts. A fait passer le brouillon de 1 à 2. Un lecteur SQLite indépendant retrouve exactement son contenu, sa modification enregistrée, le projet, la mission, le fichier et l'identifiant attendus. |
| Q01.b | Les trois tentatives de B doivent préserver A et laisser B récupérable | Enregistrer, sélectionner beta puis demander la fermeture normale renvoient chacun le message de conflit. Une action Ouvrir entre les essais impose un diagnostic différent et confirme que le fichier ouvert est encore modifié. La sélection, le chemin, la demande, le champ d'import et le code de B restent intacts. Ctrl+A puis Ctrl+C fournissent les octets exacts de B dans le presse-papiers X11. Aucun brouillon beta pendant ce conflit. |
| Q01.c | B inchangée et obsolète ne peut construire | Après réouverture de B en révision 2, A enregistre la révision 3. **Enregistrer** dans B indique « Brouillon enregistré » malgré l'absence d'écriture. Le texte de B reste en révision 2. **Construire** lance nf, qui répond « Provenance incompatible ». Les compteurs restent à 2 missions, 22 événements et 0 effet. |
| Q01.d | Une réouverture donne accès à la dernière version | L'éditeur retrouve la révision 3 de A. La sélection volontaire de beta sert alors de contrôle positif pour la comparaison du sélecteur. |

Le message de sauvegarde sans modification ne garantit aucune synchronisation. `persist` dans [drafts.nim](../../src/nf2/drafts.nim) retourne immédiatement lorsque le tampon est identique à sa copie chargée. `saveFile` affiche alors sa confirmation habituelle. Lors de la construction, `submitted` exige toujours la révision exacte. L'essai vérifie le diagnostic de nf sur sa sortie d'erreur, le statut de la fenêtre, le contenu SQL et l'absence de nouvelle mission. Il ne dépend pas de l'échec d'un fournisseur.

**Récupération opérateur pour le cas éprouvé.** Dans B, sélectionner tout le code et le copier dans un fichier privé distinct. Vérifier la copie avant toute autre action. Conserver séparément les autres champs modifiés, le cas échéant. Si la seule modification est celle du code, rétablir dans B le contenu initialement chargé par cette fenêtre, puis redemander la fermeture normale. Dans le test, le texte initial est connu et la fermeture est acceptée. Rouvrir la mission dans une nouvelle fenêtre, comparer la copie de B à la version courante de A et reporter volontairement les seules modifications voulues. Si le texte initial est inconnu, garder la fenêtre et la copie indépendante jusqu'à vérification. Il n'y a pas de fusion automatique.

### Q02 · Annuler et rétablir dans cinq zones

Les cinq zones sont le code, la demande, les chemins d'import et d'export et le plan éditable. Le pilote prépare les textes initiaux via AT-SPI. Après vérification du focus, il tape chaque marqueur par événements XTest. Le marqueur du plan est inséré dans son titre. Il compare le texte intégral après chaque combinaison.

| Contrôle | Attente | Observation sur les deux versions de GTK |
|---|---|---|
| Q02.a | Qualifier les raccourcis avant la commutation | Dans beta, Ctrl+Z restitue le texte initial et Ctrl+Maj+Z rétablit exactement la saisie dans les cinq zones. |
| Q02.b | Isoler également une édition en attente de rétablissement | Les valeurs alpha restent identiques après Rétablir, Annuler et Rétablir. Au retour dans beta, le pilote tape une nouvelle séquence puis l'annule dans les cinq zones. Le retour dans alpha et le rétablissement immédiat ne font réapparaître aucun texte de beta. |
| Q02.c | Isoler deux missions du même projet | Le pilote répète la saisie, l'annulation et le rétablissement sur l'ancienne version alpha. La version courante garde ses valeurs. Les trois contextes retrouvent leur contenu. |
| Q02.d | Préserver les données après fermeture normale | Après réouverture, les trois contextes sont relus. Les raccourcis dans alpha restent sans effet étranger et aucune construction ne démarre spontanément. |
| Q02.e | Autoriser la construction du bon plan et préserver les livraisons | **Exécuter le plan** lance une construction réelle d'alpha en rejeu. Le parent est la version actuelle. La mission finit à `done`. L'objet JSON intégral lu dans `runs.request` égale celui attendu, y compris base, prompt, workflow, révision, profil, rejeu, oracle et plafond. Les SHA-256 de tous les fichiers publiés des trois missions précédentes, dont les sources et archives, restent identiques. Les compteurs passent de 3/33/0 à 4/43/0. |

### Reproduction et portée

Utiliser le même environnement filtré que pour C01, avec Nim 2.4.2. Chaque invocation graphique dispose d'un registre temporaire privé, d'un bus D-Bus et d'un bureau Xvfb distincts. Le lanceur existant ajoute `--replay` à la commande build du vrai exécutable. Le délai contrôlé par `hold` reste réservé au scénario antérieur C01-GTK-06. Q01 et Q02 ne l'activent jamais. La limite du lanceur est de 180 secondes **par invocation**. Les essais locaux utilisent en plus `unshare --net` autour du lanceur et conservent Bubblewrap.

```bash
bash tests/test.sh
# Pour rejouer séparément les deux épreuves après compilation
bash tests/c01_gtk.sh build q01
bash tests/c01_gtk.sh build q02
```

Le job obligatoire `c01-gtk` appelle déjà `tests/test.sh`. Le script enchaîne les trois contrôles natifs, les dix-neuf contrôles C01 puis les deux scénarios supplémentaires. Les lettres a à e désignent des groupes d'assertions internes. Le retrait de xvfb-run du PATH de test renvoie un blocage explicite avec le code 1 pour chaque nouveau scénario. Voir la [description de la PR 129](https://github.com/ThomasValbret/nimfactory/pull/129) pour le SHA de publication et le lien de CI observé.

La qualification est limitée à Linux x86-64, au bureau X11 virtuel et à cet ordre déterministe d'écritures. Elle ne couvre ni toutes les courses, ni un arrêt brutal, ni la conservation de la pile d'annulation entre contextes, ni une inférence réelle. **0 USD**, aucun accès au coffre, aucune réservation ou émission fournisseur.

| Exécution locale C01-Q | Résultat et extrait expurgé |
|---|---|
| GTK 4.24.1, GtkSourceView 5.22.0 | [Suite intégrée](c01/q-suite.log) · 3 contrôles natifs, 19 C01 et 2 C01-Q réussis, code 0 |
| GTK 4.6.9, GtkSourceView 5.4.0, bibliothèques temporaires décrites plus haut | [Trois invocations graphiques](c01/q-jammy.log) · 11 C01 GTK et 2 C01-Q réussis, trois codes 0 |
| Contre-épreuve du prérequis commun | [PATH limité à dirname](c01/q-prerequisites.log) · blocages explicites de Q01 et Q02, deux codes 1 |

Les extraits conservent les repères des assertions réussies et les codes de sortie. Les messages techniques du bureau, les identifiants de processus et de fenêtres, les bases, le presse-papiers et les fichiers temporaires restent hors dépôt.
