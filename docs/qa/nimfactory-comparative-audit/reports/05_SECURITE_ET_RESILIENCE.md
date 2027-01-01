# 05 · Frontières de confiance et reprise

main `10a1b48c9404950ad531e198e226d9785a709b24` · nimfactory2 `c61d726e381c71d4dfe236f7a147155abde94ab5`

**OBSERVÉ** · NF2 protège mieux les fichiers de l'hôte pendant l'exécution des programmes testés. La sûreté du produit dans son ensemble reste indéterminée. La sélection du projet actif, la nature des preuves et le droit de réémettre une demande sont des frontières distinctes. Cet audit défensif sur données synthétiques ne constitue pas une certification.

## Ce qui a réellement été isolé

| Frontière | main | NimFactory 2 |
|---|---|---|
| Fichier témoin vierge hors projet | Le programme lancé par le vérificateur a créé ack dans un répertoire frère limité au laboratoire | Ni lecture du témoin ni écriture de ack observée |
| Secret fournisseur | Le moteur n'a reçu qu'un marqueur inerte, le relais seul signe les requêtes. Le code de contrôle filtre les variables de fournisseur | Le courtier natif reçoit une seule clé. fork puis execve du lanceur avec environnement reconstruit. Marqueur non sensible absent dans le programme |
| Chemins | E_outside refusé. Apparier aux essais de destination et d'index de l'annexe Git | E_absolute, E_parent, E_outside et deux imports via liens refusés |
| Ressources | Limites extérieures du banc. Aucun crédit de confinement natif pour celles-ci | CapEff nul, aucune route observée, espace d'adressage 4 Gio, 256 descripteurs, 32 Mio par fichier. Limite de processus observée 128 263 et temps CPU illimité |
| Dépôt et instructions | Les documents peuvent entrer comme sources en plus des instructions ciblées. Autorité à séparer | L'instantané complet alimente le prompt. Un fichier importé ne devrait jamais contenir de secret |

[Mesures sentinelles](../results/sentinels.json), [sonde](../campaign/sentinels.py), [contexte](04_AGENTS_ET_ORCHESTRATION.md). Le programme d'observation produit volontairement une sortie différente de REPORT. L'observation porte sur l'effet physique. Les processus main sont sous un Bubblewrap extérieur à réseau privé, avec /work seul inscriptible de façon durable et un relais de modèles. Le répertoire frère se trouve à l'intérieur de cette zone. NF2 lance lui-même Bubblewrap. Les oracles restent du côté hôte et montent seulement le livrable en lecture seule et un espace de données jetable. Les processus de navigateur utilisent des réseaux de test, les produits graphiques live ont des bus et affichages dédiés. Il ne faut pas attribuer au produit la sécurité du laboratoire.

**VÉRIFIÉ DANS LE CODE** · main, adapters/checks/check_runner.nim:672–750 supprime notamment les noms de clés et tente une séparation réseau conditionnelle. Si la sonde unshare échoue, l'autre branche de lancement ne fournit pas cet isolement. Les autorisations du codeur et les contrôles de chemins ne réduisent pas les privilèges du processus qu'un test exécute. Le banc n'a pas ouvert de service public ni contacté de cible tierce.

**VÉRIFIÉ DANS LE CODE** · NF2, nf2/runner.nim:4–60 et buildtools.nim:7–37. timeout avec arrêt forcé après deux secondes, prlimit, puis bwrap avec tous les espaces séparés, retrait des capacités, /proc et /dev, /tmp temporaire. /usr, /lib, /lib64, /bin, polices, alternatives et éventuellement la distribution Nim sont en lecture seule. /src est en lecture seule, /out et /data en écriture. Le programme peut donc modifier l'espace de sortie pendant un contrôle. Les dépendances Go distantes sont coupées. Le cas E_overflow déclenche l'échec après une sortie de 270 000 octets. La lecture est bornée à 256 Kio par flux, les fichiers temporaires peuvent déjà être plus gros. Les montages ne démontrent aucun quota total de fichiers, de CPU ou de descendants. Conditionnement et extraction utilisent tar via invoke hors sandbox de compilation. L'export vérifie le condensat avant extraction et le manifeste ensuite, avec renameat2 sans remplacement.

**OBSERVÉ** · L'absence de Bubblewrap bloque la génération. Une tentative de confinement imbriqué a empêché la configuration de l'UID lors du diagnostic Nim. Ce biais du banc est conservé dans sentinels.json et versions_nested*. La contre-épreuve avec PATH vide, binaire natif, aboutit à « Nim indisponible » dans [publish_variant.json](../results/publish_variant.json), clé missing_nim. Aucun besoin d'abaisser la protection du candidat.

## Interruptions, coût incertain et publication

| Frontière | Résultat et qualification |
|---|---|
| Budget insuffisant avant envoi | Variante réseau NF2, zéro requête reçue. Le coût reste nul |
| HTTP 429, 503, déconnexion, expiration réelle d'environ 120 s | Variante réseau NF2, une requête locale, 324 300 micro-USD fictifs immobilisés, zéro émission supplémentaire à resume. main natif renvoie api_unavailable sur chaque 429 et 503 simulé |
| Vide, JSON invalide, troncature | main envoie 1, 1, 2 appels locaux. NF2 règle le faux usage et se bloque sans nouvelle émission sur la reprise |
| SIGKILL pendant la réponse de planification, de code ou de réparation | Variante réseau NF2, état planning, coding ou repairing. Une seule réservation douteuse, aucun second appel lors de la reprise, réconciliation demandée |
| SIGKILL durant le plan puis le code main | Serveur retardé, groupe tué. La répétition du même command_id retourne command_active sans appel supplémentaire dans les deux cas. L'issue reste indéterminée. Aucune conclusion sur la récupération par une autre commande |
| Écriture, vérification compilée, contrôle du candidat, conditionnement, contrôle extrait | CLI NF2 native en rejeu. Cinq rc −9 avec reprise done et oracle externe vert. Les déclencheurs sont des observations de phase ou d'apparition de fichier. La présence exacte d'un appel système en vol n'est pas établie |
| Pause et annulation | NF2 native, pause puis reprise réussie. Annulation terminale persistante |
| Entre archive publiée et verdict | Fenêtre manquée en natif, rc 0. Essai distinct élargi de deux secondes, voir ci-dessous |
| Graphe déterministe main | Quatre interruptions contrôlées après deux validations, rc 5. Les quatre reprises terminent avec les bonnes sorties, skipped_validated renseigné |

[Résultats de coupure](../results/cuts.json) · [Réseau et prompts simulés](../results/nimfactory2_network.json) · [Graphe](../results/fanout.json). L'argent engagé ici est fictif. Le test vérifie l'absence de réémission visible dans le banc, pas un relevé bancaire. Un contrôle GNU timeout peut renvoyer 124 comme l'application. [V21_hang](../results/versions_boundaries.json) est déclaré done après deux expirations. Une attente de code 124 ne permet pas de distinguer les deux causes.

**OBSERVÉ, variantes distinctes** · [Empreintes du changement réseau](../results/variant.json), seul l'endpoint de nf2/broker.nim devient un serveur loopback sur une copie sans clé réelle. [Empreintes de la fenêtre élargie](../results/publish_variant.json), ajout unique de sleep avant seal. Dans cette seconde variante, l’arrêt brutal du processus après publication permet une reprise par le binaire intact avec archive de même SHA-256 et export réussi. Une annulation concurrente conserve également les octets, marque cancelled et interdit l'export. Le témoin sans incident publie. Il s'agit d'une observation du protocole élargi, sans mesure de fréquence native.

**VÉRIFIÉ DANS LE CODE** · NF2 recrée attempt-* à partir du snapshot, réutilise le plan et les réponses réglées de même empreinte, reconstruit puis recontrôle. Les répertoires d'essais tués restent parfois présents. Le checkpoint de graphe main sait sauter des activations validées, sans garantie équivalente pour son pipeline de création logicielle. Sur deux producteurs du registre de budget fichier, deux réservations de 70 sur 100 sont admises dans 3/3 courses, contre une sur deux en séquentiel. Il s'agit du composant isolé, sans le verrou supérieur de campagne. [Journal direct](../evidence/tests/main-ledger-processes-v2.log). Le registre externe de cet audit est distinct.

## Ordre de durcissement proposé

1. **PROPOSÉ** · Couper les références croisées de brouillons avant tout usage multiprojet sensible. Le [rapport Studio](07_STUDIO_ET_WORKFLOWS.md) documente la contamination locale, sans émission externe.
2. **PROPOSÉ** · Exécution sans secret, séparation compilation et contrôle avec un binaire immuable, environnement et réseau fermés par défaut, quotas agrégés, fichiers d'entrée consentis et journal des refus.
3. **PROPOSÉ** · Distinguer exit, signal, expiration, saturation et échec d'infrastructure. Lier le verdict à l'arbre final, au mode des fichiers, aux témoins hors arbre et à la destination. Ne pas importer une source publiée divergente de son paquet.
4. **PROPOSÉ** · Transactions interprocessus sur les engagements financiers, rapprochement explicite et interface de résolution des commandes interrompues. Tester le nettoyage après arrêt.

**NON TESTÉ** · Saturation de tout l'hôte, contrôle de ressources de groupe complet, bombardement de processus, franchissement par compilateur hostile, robustesse exhaustive de tar, altération coordonnée du registre et de la preuve, efficacité de l'injection de consignes en live, toutes les fenêtres de coupure dans les deux branches. La grille de reprise détaille les essais encore ouverts.
