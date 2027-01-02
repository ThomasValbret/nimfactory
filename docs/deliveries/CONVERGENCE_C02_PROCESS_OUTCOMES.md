# C02 · Prouver la terminaison avant la livraison

Une application peut retourner 124 ou 125 volontairement. Pour réussir, il faut désormais établir la fin régulière de la commande attendue, l'intégrité de la collecte et l'égalité prévue par son contrat, sur le candidat puis sur le paquet extrait.

## Références et périmètre

- Base testée avant correction, C01-Q `19ba34d56666a66c74f5ecafc0404aa7ff9a4182`. La [PR 129](https://github.com/ThomasValbret/nimfactory/pull/129) était encore ouverte au départ. Sa fusion autorisée dans `nimfactory-convergence` a produit `4496008cc1fc1c580cc5cdb10551abc1bc26a997`. Les deux arbres valent `084375c8550fbd01a010a94b6a93270715f84d1d`. Le diff depuis la base intégrée est donc identique au diff depuis C01-Q.
- Banc rouge seul `2f0c85c412e8afc799ebc193c902950060e9128e`. Produit et banc qualifiés `a9346880dc67f9e3d17bd96ad64c3aa7a4961f35`, branche `feat/convergence-c02-process-outcomes`. La tête contenant ce reçu et la relation entre les deux parents du commit CI sont consignées dans la PR. Le workflow vérifie les parents réels au lieu de déduire une fusion de la présence d'un commit GitHub Actions.
- Référence historique en lecture seule, [V21_hang dans l'annexe](https://github.com/ThomasValbret/nimfactory/blob/311450097200006a0f190475d385c8b6fae37551/docs/qa/nimfactory-comparative-audit/reports/annexe_versions.md#L69-L72). Voir aussi `results/versions_boundaries.json`, `campaign/versions_boundaries.py` et rapports 05 et 09 au même SHA. Le délai de l'oracle historique était de 1,5 s. Le banc C02 indépendant accorde 2 s au témoin, le produit conserve 10 s.

## OBSERVÉ · Contre-épreuve

Les trois replays fixent le même plan, un contrôle positif `ok` qui doit imprimer `ok\n`, puis `stop` avec deux flux vides et une sortie attendue 124. Le programme varie seul. Le pilote lit SQLite en lecture seule, les premiers contrôles, l'état final et les effets. Il rapproche le paquet du condensat du reçu, vérifie les sources exportées et exécute la source puis la livraison dans un autre Bubblewrap. Les réponses de réparation reproduisent le candidat, ce qui arrête la boucle sans épuiser le rejeu.

| Cas | Oracle | Avant C02 | Après C02 |
|---|---|---|---|
| good | sortie 124 | livré | livré, sortie 124 après export |
| different | sortie 3 | refusé | refusé, sortie 3 conservée |
| sleeper | sommeil de 30 s, délai indépendant dépassé | deux `ok=true`, 124, livré en 20,126 s | `expired` au premier contrôle, code inconnu, échec après proposition identique, aucune publication |
| package | sortie 124 sur le candidat, sommeil seulement sous `/source/` pour l'oracle | non exercé | `expired` sur l'extrait, promotion bloquée |

Le test `package` utilise le vrai chemin de l'interpréteur Python et le vrai tar. Le binaire de production n'a aucun point d'injection pour cet essai. Les observations et codes de la CLI figurent dans [la trace rouge](c02/reference.log), [la trace finale](c02/suite.log) et [la matrice](c02/results.json). Un code CLI 3 signifie que la mission n'est pas livrée. Il ne décrit pas la fin du programme testé.

## VÉRIFIÉ DANS LE CODE · Décision et autorité

Dans `runner.nim` à la référence, `waitpid` observait GNU timeout devant prlimit et Bubblewrap. Le délai devenait l'entier 124 et la collecte remplaçait encore l'entier par 125 au-delà de 256 Kio. `checks` comparait l'entier et les flux. `seal` acceptait des booléens pour le paquet. Changer d'entier réservé ou préserver le statut du lanceur aurait laissé une collision possible et aucune preuve d'exécution effective.

Le correctif sépare quatre responsabilités.

1. [supervision.nim](../../src/nf2/supervision.nim) crée un superviseur privé par invocation. Le processus avant `execve` prépare groupe, répertoire, limites, redirections et fermeture à l'exécution. En cas d'échec, il enregistre l'étape et errno dans un fichier privé fermé à l'exécution. Le superviseur reste hors des montages du candidat. Le lancement conserve les plafonds de 32 Mio par fichier, 4 Gio d'espace d'adressage et 256 descripteurs sans relever une limite déjà plus basse.
2. En direct, le statut brut de `waitpid` porte sur l'outil hôte, notamment tar. En confinement, il porte sur **Bubblewrap**. La voie réservée `--json-status-fd` doit aussi avoir fourni un PID de démarrage et un statut final concordant. Bubblewrap ferme ce descripteur côté programme. Aucune chaîne de stdout ou stderr ne sert de statut. Une préparation ou un exec non confirmé bloque. Le statut interne a la sémantique du shell. À partir de 128, une ambiguïté subsiste entre sortie et signal, donc le verdict reste indéterminé. Les codes publics restent dans 0 à 125. Voir [le manuel Bubblewrap](https://manpages.debian.org/unstable/bubblewrap/bwrap.1.en.html) et le traitement de la confirmation d'exécution dans [0.6.1](https://github.com/containers/bubblewrap/blob/v0.6.1/bubblewrap.c#L437-L455) et [0.13.1](https://github.com/containers/bubblewrap/blob/v0.13.1/bubblewrap.c#L454-L482).
3. L'horloge monotone démarre avant la préparation. Après un `waitpid(WNOHANG)` sans fin à l'échéance, le superviseur inscrit la décision d'expiration avant TERM. Une sortie 0 ou 124 ultérieure ne l'efface pas. Une fin observée trop tard sans cette décision reste indéterminée. Après 2 s de grâce, KILL peut être envoyé au groupe, suivi de 2 s d'attente et d'au plus 2 s pour les descendants adoptés. `--new-session` peut séparer un groupe interne. Le protocole conserve `--unshare-all`, `--die-with-parent` et le [cycle de vie de l'espace PID](https://man7.org/linux/man-pages/man7/pid_namespaces.7.html). Le sous-récolteur privé attend jusqu'à ECHILD, en ciblant ses seuls enfants encore actifs. Un rapport absent ou un nettoyage incertain interdit de conclure au succès. Le parent garde une échéance supplémentaire de 8 s pour le superviseur.
4. [outcomes.nim](../../src/nf2/outcomes.nim) définit l'observation v1. Par défaut elle est indéterminée. `exit`, `rawStatus`, `signal` et `sandboxStatus` sont optionnels. `deadlineMs` est la durée allouée. `durationMs` inclut supervision et collecte. `expired`, `forced` et `cleaned` décrivent les décisions et la collecte des processus. Chaque flux conserve sa taille finale observée, le nombre d'octets recueillis et sa troncature propre. Un flux inconnu vaut `null`. Le préfixe conservé reste limité à 262 144 octets par flux. Les aperçus hexadécimaux utilisent les octets originaux et les diagnostics textuels échappent les octets non ASCII.

[buildtools.nim](../../src/nf2/buildtools.nim) exige une observation admissible avant les comparaisons exactes. L'exception préexistante pour les avertissements GTK du smoke planifié reste limitée à son cas et exige la collecte complète. Pour le lancement graphique, seule la réussite du lanceur Xvfb est recevable, avec le témoin de fenêtre côté hôte. Un retour non nul ambigu bloque. [engine.nim](../../src/nf2/engine.nim) journalise compilation, contrôles, tar et extraction. Une erreur de préparation ou une observation indéterminée arrête la mission sans demander de réparation du code. Un dépassement de délai du candidat peut encore déclencher la politique de réparation bornée.

[store.nim](../../src/nf2/store.nim) exige `proofVersion=1`. La clôture relit plan et oracle du registre et contrôle provenance, phase, ordre, cas, étapes, arguments, statuts, tailles et condensats des flux exigés. Elle exige les observations de compilation, conditionnement, extraction, candidat et paquet, y compris les contrôles indépendants quand ils existent. Ce contrôle de cohérence suppose le registre et le superviseur de confiance.

## OBSERVÉ · Compatibilité et qualification locale

- `R01–R13` couvrent les codes réguliers, la décision de délai, les signaux directs, les collisions derrière le lanceur, les pannes de préparation, chaque borne par flux, les octets bruts, les faux diagnostics, les descendants et deux invocations concurrentes. TERM intercepté puis sortie 0 ou 124 reste une expiration. TERM ignoré conduit à KILL confirmé en direct en 3 011 ms pour 1 s allouée. Les deux descendants détachés ont laissé le marqueur initial et aucune écriture retardée 2,2 s après le retour. Leurs commandes ont duré 60 et 1 010 ms.
- `E01–E06` utilisent le moteur réel. Les sorties 125 de Python et Nim passent le plan et l'oracle avant et après extraction, puis hors du registre. 40 altérations d'un reçu réel, dont des observations absentes, expirées, tronquées ou contradictoires, sont refusées sur une copie SQLite. L'original est accepté. Le binaire de test `-d:c02MissingBwrap` pointe uniquement le lanceur vers `/dev/null/bwrap`. Il échoue sans réparation. La reprise avec le vrai moteur conserve cet échec et reconstruit avant promotion. Un montage invalide a aussi été refusé avec le vrai Bubblewrap.
- `NR` conserve les trois témoins natifs, 19 contrôles C01 et deux scénarios C01-Q. La [suite locale](c02/suite.log) s'est terminée avec le code 0 en **203 s**. Les avertissements dconf et Mesa du bureau virtuel sont exclus de ce relevé d'assertions. Aucun déclenchement du garde-temps externe. Rejeu uniquement, budget, réservations, envois et coût fournisseur nuls.
- Aucune migration SQLite. [Essai croisé](c02/historical.log) sur deux reçus produits par C01-Q, dont la livraison V21 erronée. `inspect` et `resume` terminal renvoient le reçu inchangé. `export` contrôle le digest, la nouvelle extraction et le manifeste et rend `proofVersion: null` pour l'historique. **Un ancien `done` peut donc encore être exporté avec son défaut.** Pour certifier le comportement, lancer une nouvelle mission. Une reprise non terminale repasse par les observations courantes. Une ancienne preuve seule n'autorise aucune nouvelle clôture.
- [Écarts intermédiaires](c02/diagnostics.json). Un premier export d'un reçu historique s'est arrêté par SIGSEGV lors de la sérialisation d'une référence JSON absente. La correction écrit explicitement `null`. Le banc obligatoire couvre aussi cette lecture sur une copie synthétique. Un lancement Xvfb a renvoyé 1 au témoin hôte pendant une exécution intermédiaire. La mission a été bloquée sans publication, la suite a échoué. Les six répétitions ciblées avec le lecteur corrigé puis six avec le produit final ont réussi dans des registres distincts.

## INFÉRÉ · Limites de l'observation

La déconnexion du premier client `xwininfo` peut précéder la connexion GTK. `-noreset` garde le même serveur X privé entre ces clients jusqu'au nettoyage par `xvfb-run`, sans modifier l'isolation réseau. La cause exacte de l'échec intermittent reste incertaine puisque les essais intermédiaires n'ont pas reproduit cette panne à volonté.

L'observation s'arrête à la commande lancée. Elle ne localise pas un signal derrière tous les interpréteurs, ne prouve pas une pénurie mémoire ou CPU et ne garantit pas la fiabilité des sous-commandes d'un script arbitraire. La collecte mesure le contenu final de fichiers temporaires et ignore l'historique des réécritures volontaires de ces fichiers. Les erreurs d'infrastructure imposent de vérifier la machine avant de relancer. Un processus dans une attente noyau ininterruptible pourrait dépasser les bornes usuelles. La campagne établit le nettoyage des cas testés.

## NON TESTÉ · Hors C02

Pas d'inférence en ligne, d'épuisement réel des ressources, de qualification exhaustive des courses, des autres noyaux ou de toutes les piles de compilation. Le témoin graphique vérifie le processus et la visibilité de la fenêtre. La couverture sémantique du brief, les fichiers obligatoires, les quotas agrégés, l'intégrité physique du parent V22 et l'idempotence générale restent distincts. Dans C01, le message « Brouillon enregistré » sur une version inchangée peut encore apparaître sans synchronisation.

## Reproduction hors ligne

Linux x86-64, Nim 2.4.2 sous `/opt/nim-2.4.2`, compilateur C, en-têtes Linux avec `CLOSE_RANGE_CLOEXEC`, libc exposant `close_range`, procfs, autorisations de création des espaces de noms Bubblewrap et outils indiqués dans [le workflow](../../.github/workflows/c01.yml). Environnement local détaillé et SHA-256 dans [results.json](c02/results.json). Les références de commandes de l'ancien chemin sont `timeout --help` (GNU 9.12), `prlimit --version` (util-linux 2.42.4) et les manuels locaux de prlimit et bwrap. L'option `--json-status-fd` est obligatoire. Aucune désactivation d'une protection hôte.

Depuis la tête C02, dans un espace dédié et sur un hôte autorisant `unshare --net` pour l'isolation additionnelle du banc local, exécuter les commandes suivantes. En CI, le bureau et chaque sandbox ont les mêmes contrôles obligatoires. La CI filtre l'environnement et utilise le confinement natif de chaque programme, sans l'espace réseau extérieur de ce serveur.

```bash
set -eu
umask 077
bench=$(mktemp -d)
mkdir "$bench/home" "$bench/ref" "$bench/ref/build"
base=19ba34d56666a66c74f5ecafc0404aa7ff9a4182
git archive "$base" | tar -xf - -C "$bench/ref"
offline() {
  env -i HOME="$bench/home" PATH=/opt/nim-2.4.2/bin:/usr/local/bin:/usr/bin:/bin \
    LANG=C.UTF-8 TZ=UTC PYTHONDONTWRITEBYTECODE=1 unshare --net -- "$@"
}
(cd "$bench/ref" && offline nim c -d:ssl -d:release --hints:off -o:build/nf src/nf.nim)
git show 2f0c85c412e8afc799ebc193c902950060e9128e:tests/c02_v21.py > "$bench/red.py"
offline python3 "$bench/red.py" "$bench/ref/build/nf" --baseline
offline bash tests/test.sh
offline python3 tests/c02_v21.py "$bench/ref/build/nf" --baseline --reader build/nf
```

Le code zéro du **pilote rouge** signifie que les trois comportements historiques, y compris le faux succès, ont été retrouvés. `bash tests/c02.sh` relance seulement le lot après compilation de `build/nf`. Les gardes externes de 70 et 300 s invalident la suite si elles interviennent. Les commandes de build et les délais internes sont dans [test.sh](../../tests/test.sh), [c02.sh](../../tests/c02.sh) et [le pilote](../../tests/c02_v21.py). Le filtre des journaux conserve les empreintes, états synthétiques, observations, assertions et code final. Les bases temporaires et binaires sont exclus du dépôt.
