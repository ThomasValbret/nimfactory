# 06 · Coût de la qualité obtenue

main `10a1b48c9404950ad531e198e226d9785a709b24` · nimfactory2 `c61d726e381c71d4dfe236f7a147155abde94ab5`

**OBSERVÉ** · Les 119 exécutions ou amendements lancés avec un compte payant ont chacun une entrée clôturée. Le compte comprend les diagnostics et les échecs. Les deux plafonds indépendants de 15 USD remplacent le plafond initial selon la dernière instruction opérateur. Aucun engagement inconnu subsistant. L'essai local, les simulations, les lectures de catalogue sans génération et la consommation de Codex sont en dehors de ce compte.

| Compte | Unités de campagne | Appels¹ | Entrée | Cache signalé | Sortie | Estimé USD | Marge indicative USD |
|---|---:|---:|---:|---:|---:|---:|---:|
| OpenAI | 101 | 463 | 888 486 | 105 600 | 159 179 | 1,311560 | 13,688440 |
| Ollama Cloud | 18 | 127 | 332 781 | inconnu | 65 424 | 0,064962 | 14,935038 |

¹ Pour main, demandes HTTP arrivées au relais privé avec utilisation renvoyée par le fournisseur. Pour NF2, effets fournisseur réglés en base avec compte de tokens. Une ligne model_dispatched avant l'envoi ne prouverait pas une émission. Pas de capture TLS ou de compteur fournisseur indépendant sur NF2. Pour OpenAI, 0,896283 USD sont attribués à main et 0,415277 USD à NF2. Le nombre d'essais et leur difficulté diffèrent au-delà de la grille commune. [Réservations](../results/reservations.json), [rapprochement par mission](../results/costs.csv), [agrégats](../results/summary.json).

**DOCUMENTÉ** · Prix publics consultés le 1er janvier 2027, par million de tokens. [GPT-5.4 mini, instantané et barème](https://developers.openai.com/api/docs/models/gpt-5.4-mini) 0,75 USD en entrée, 0,075 en cache et 4,50 en sortie. [Grille Ollama, mimo-v2.6-flash](https://ollama.com/pricing) 0,14 USD en entrée, 0,0028 en cache et 0,28 en sortie. Chaque calcul estimatif arrondit au microdollar supérieur par appel. Ollama utilise les compteurs prompt_eval_count et eval_count, au prix courant non remisé, sans crédit de cache supposé. Les remises horaires, abonnements, taxes et ajustements de compte ne sont pas connus. **Estimation d'usage, aucune facture consultée.** Le catalogue Cloud est public, les générations authentifiées établissent l'accès effectif.

**VÉRIFIÉ DANS LE CODE** · campaign/gateway.py verrouille le journal entre processus. Chaque appel du relais réserve 1,10 USD pour OpenAI ou 0,90 pour Ollama avec modèle imposé, chemin fixé et rejet des outils payants. Pour OpenAI cela couvre même 400 k d'entrée et 128 k de sortie au barème standard. Côté Ollama, on provisionne plus que le coût de deux millions de tokens au tarif de sortie retenu. Le relais borne en plus la taille et le nombre de demandes. NF2 a un plafond interne de 1,20 USD par demande et registre de série, avec 1,40 USD réservés à l'extérieur avant de lancer le binaire. Les réservations internes, incluses dans ce montant, figurent dans effects de chaque résultat. Le moteur réserve 400 k d'entrée et son maximum de sortie selon l'étape. Le montant immobilisé n'est jamais additionné au coût déjà réglé. Aucun identifiant payé enregistré n'est relancé par défaut. Toute reprise avec tarifs modifiés nécessite de recalculer les marges.

## Mesure comparative

| Configuration | N | Succès | Appels | Entrée / cache / sortie | Estimé USD | Dont non réussies | USD par réussite¹ | Médiane s | Pic Kio² |
|---|---:|---:|---:|---|---:|---:|---:|---:|---:|
| main standard OpenAI | 25 | 1 | 40 | 77 281 / 27 520 / 34 232 | 0,193447 | 0,163451 | 0,193447 | 6,13 | 32 068 |
| main compact OpenAI | 25 | 13 | 213 | 500 680 / 47 744 / 39 534 | 0,521263 | 0,252471 | 0,040097 | 15,63 | 36 412 |
| NF2 OpenAI | 25 | 20 | 85 | 61 814 / 0 / 31 756 | 0,189295 | 0,045756 | 0,009465 | 9,22 | 30 996 |
| main compact Ollama Cloud | 18 | 11 | 127 | 332 781 / — / 65 424 | 0,064962 | 0,021272 | 0,005906 | 24,02 | 34 596 |

¹ Toutes les dépenses du groupe divisées par les réussites. Les refus précoces de main standard abaissent le temps médian. Sur les **dix mêmes paires réussies** de main compact et NF2 en OpenAI, les coûts cumulés passent de 0,199360 à 0,066139 USD. La différence est proche d'un facteur trois. Sur les dix paires réussies par main Cloud et NF2 OpenAI, main coûte 0,039808 contre 0,063446 USD, avec un autre modèle. Sur la série répétée correspondante main Cloud atteint 11/18 contre 16/18 pour NF2 et 9/18 pour main compact OpenAI. Il existe donc une configuration moins chère pour certaines demandes simples. Il manque le croisement NF2 × Ollama pour attribuer la différence au moteur. Voir [table d'appariement](../results/pairs.csv). Les numéros de répétition associent deux tirages distincts sans graine commune.

² wait4 sur le processus lancé, charge de compilation concurrente, chemins de sous-processus différents. Ce pic et cpu_s ne donnent pas la mémoire totale simultanée ni les secondes CPU de tous les descendants. Ne pas interpréter le CPU du superviseur bwrap comme celui d'une compilation. main renvoie des arbres de sources, NF2 des paquets, donc tree_bytes ne mesure pas un avantage de compacité. Sur 25 essais NF2 les 24 arbres exportés totalisent 2 716 557 octets et les archives 1 576 923 octets. Les sources générées ne comprennent pas les échecs sans arbre. [Ventilation par catégorie](../results/categories.csv). Le coût par obligation n'est pas comparable entre une exigence de module et plusieurs cas d'arité, ni entre plans fragmentés différemment.

**OBSERVÉ** · Les nœuds demo.slow à travail imposé identique (attente 80 ms, runtime/executor/handlers.nim) donnent 188 → 116 ms à deux voies et 353 → 113 ms à quatre, médianes de trois passages par mode. Tous les résultats sont triés et exhaustifs. Les quatre reprises contrôlées signalent les activations déjà validées. Sur la variante NF2, quatre requêtes de code à 350 ms se recouvrent par paires entre 29 et 744 ms. [Mesures main](../results/fanout.json) et [NF2, parallel4](../results/nimfactory2_network.json). Gain démontré sur attentes indépendantes. Qualité du travail multi-agent à temps et coût constants **NON TESTÉE**.

**PROPOSÉ** · Mesurer séparément le coût de planification admise, du premier artefact, du premier échec externe et de la remise. Fixer un seuil de coût marginal par obligation encore rouge. Un arrêt précoce pour défaut d'admission ne doit jamais rapporter un avantage économique. Fixer d'abord un plancher de qualité et plafonner les faux succès.
