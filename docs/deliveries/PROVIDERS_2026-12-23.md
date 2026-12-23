# Fournisseurs, Ollama Cloud et catalogue tarifaire — reçu du 23 décembre 2026

## Identité du candidat

- **Source après corrections des fixtures CI : `745fc4a423cb6c872507f86be7b1d55f96dad53d`.**
- Arbre Git corrigé : `8944005783fe997d6d606e31f931849c15112560`.
- Source initiale : `a28606e6e2beb2d2128d125ed3387d1c08364d4a` ; arbre `a0866faab78a59c7dc042673ce1d5a4d9c699087`.
- Base main : `0bc23a064d48c7178d5375a94b826a47953ed503`.
- Nim **2.4.2**, compilateur construit au SHA `b27dcb4f70883978e984e427cc24b64eeb7c875f`.
- NimAgentLibrary : `7c8ce9233034fec7aa9743d30cd2a341a764c23a` ; nimgraph : `ea802b771f04369fd9227ddc15984e25f15f5a81`. Pins et vendors inchangés.

Le commit source initial publié par le connecteur GitHub a un arbre strictement identique au commit local `f814cc346dd6add01d149a48b9dcb9f4ff3548f1`. La source corrigée a un arbre strictement identique au commit local `54a9d033da2e96bd236853a3df526d043138080b`. L'égalité de chaque paire d'arbres a été vérifiée avant publication. Les différences de SHA de commit proviennent des métadonnées et de l'historique Git, pas des fichiers. Les documents de ce reçu sont ajoutés séparément des commits source.

**Dépense fournisseur : 0 EUR. Aucune inférence réelle. L'enveloppe de 10 EUR autorisée pour Ollama Cloud reste intacte.**

## Comportement livré

Le registre pur décrit 15 configurations : OpenAI, Anthropic, Gemini, Ollama local, Ollama Cloud, LM Studio, llama.cpp, OpenRouter, Groq, Mistral, DeepSeek, Together, Fireworks, xAI et endpoint compatible OpenAI explicite. L'identité de facturation reste distincte du protocole de transport.

Les modèles sont découverts par GET avec pagination bornée. Chaque observation porte l'endpoint, une source, une date et une expiration. Le tarif s'applique à l'identité exacte **fournisseur + endpoint + modèle**. Les montants sont des chaînes d'entiers en micro-USD ; les taux utilisent explicitement les micro-USD par million de tokens. Absence, expiration, domaine tarifaire non pris en charge ou ambiguïté donnent `unknown`.

Trois lecteurs de prix sont implémentés : tableau officiel Ollama Cloud, prix JSON OpenRouter et prix JSON xAI. Les autres sources ont une méthode d'import de snapshot vérifié, documentée dans [PROVIDERS.md](../PROVIDERS.md). La présence d'une URL tarifaire dans un descripteur ne signifie pas que son HTML est automatiquement extrait.

La CLI fournit `providers list|models|prices|refresh|import|inspect`. Un rafraîchissement incomplet des modèles ne remplace pas le catalogue précédent. La première création et l'import sont atomiques. Studio expose la même projection via `GET /api/providers` et son onglet Fournisseurs ; il montre l'endpoint pour distinguer les modèles homonymes. La vue ne lance ni inférence ni récupération distante dans la boucle de l'interface.

Ollama Cloud utilise la route native `/api/chat`, avec clé propre et modèle explicite. Sa documentation ne garantit pas les structured outputs : les profils directs admis conservent leur obligation structurée, mais le transport passe en `consumer_json`, sans prétendre à un mode JSON natif. Le contenu doit être un objet JSON strict avant sa validation métier. Le reçu distingue protocole et mode de sortie.

Les réservations consultent le devis du même `BrokerPort` que l'envoi. Les projections projet conservent son montant exact au lieu de recalculer un tarif depuis le nom du modèle. Un coût inconnu reste inconnu après un reçu ultérieur connu ; le sous-total connu survit à la reprise. Un refus attesté avant envoi libère sa réservation. Une interruption après envoi reste inconnue et n'est pas relancée automatiquement par le SDK.

## Vérification exécutée

Les journaux et leurs empreintes sont dans [le reçu machine](../qa/providers_2026-12-23/receipt.json). Les compilations et tests n'utilisent aucune clé réelle.

| Contrôle | Résultat et portée |
| --- | --- |
| Contrats purs du catalogue | 7 cas verts : identité, prix entiers, fraîcheur, débordement, schéma fermé et domaine de contexte. |
| Découverte du catalogue | 11 cas verts : pagination, unités, dérive de format, redirections, secrets réémis, limites, frontière xAI. |
| Identité/configuration/coûts | 9 cas verts : clés distinctes, endpoint effectif, absence de gratuité implicite, politique hors ligne. |
| Transport broker sur serveurs loopback | 9 cas verts, dont endpoint générique sans clé, route Cloud native, JSON contrôlé par consommateur, tentative unique et tarif exact. |
| Accumulation des reçus | 6 cas verts, dont sous-total connu conservé malgré total inconnu et reprise. |
| Service partagé du catalogue | 9 cas verts, dont première création, import atomique, conservation après échec HTTP et erreur visible dans Studio. |
| Ancienne suite broker/prix/profils directs | Verte ; assertions positives de coût conservées avec catalogue synthétique lié à l'endpoint. |
| Builder et ledger | Suite de sécurité verte, avec nouveau témoin de refus de trace avant envoi. |
| Codeur outillé et reprise budgétaire | Deux suites existantes vertes ; contrôle d'isolation réseau `b1_network_closed` sauté car `unshare` indisponible. |
| Contrats purs et garde de campagne R6 | `test_contracts_purity: ok` et `NF_R6_CAMPAIGN_GUARD_OK`. |
| CLI compilée, véritable GET loopback | Rafraîchissement réussi de 29 modèles, première écriture du catalogue, zéro inférence. |
| Studio compilé | HTTP 200, 15 fournisseurs, 517 modèles ; projection des modèles exactement égale à la CLI, ressources embarquées servies. |

Les sept suites du script ont été exécutées en intégration, puis les suites affectées par les derniers correctifs ont été rejouées : transport, application et sécurité du builder. Les deux anciennes suites projet ont précédé les dernières corrections de préflight ; leurs sources moteur suivies sont inchangées. Ce reçu local ne remplace pas la **CI complète sur le HEAD exact de la PR**. La CI ajoute le script providers au shard `recent`, conserve les témoins historiques et impose le témoin Chromium dans le shard Studio.

### Témoins rouges conservés

- Serveur générique sans authentification : refus avant envoi et zéro requête observée, puis succès avec une requête sans clé empruntée à OpenAI.
- Refus `trace_unavailable` : 50 000 micro-USD et un envoi restaient réservés ; après correction, réservations et envois fournisseur sont nuls. `brokerSends` reste 1 conformément à son contrat : il compte le passage dans BrokerPort, pas le POST fournisseur. Une assertion nouvellement ajoutée a été corrigée pour respecter cette distinction ; aucune assertion historique n'a été affaiblie.
- Perte du sous-total à la reprise : une séquence de montants connus 42 puis 37 donnait 37 ; elle conserve désormais 79, tandis que le total reste inconnu si une tentative reste non résolue.
- Le worker catalogue a reproduit puis corrigé la réémission d'une clé sous échappements Unicode et la frontière xAI : le tarif long contexte commence au seuil, pas au-delà du seuil.

### Observations officielles, distinctes d'une qualification d'inférence

GET anonymes exécutés le 23 décembre 2026 :

| Source | Observation traitée par l'adaptateur |
| --- | --- |
| `https://ollama.com/api/tags` et `https://ollama.com/pricing` | 29 modèles ; 23 tarifs exploitables ; 6 identifiants sans correspondance exacte exploitable. |
| `https://openrouter.ai/api/v1/models?limit=1000&offset=0` | 488 modèles ; 268 tarifs exploitables ; 220 restent inconnus en raison de frais supplémentaires, composants non pris en charge ou prix dynamiques/invalides. |

Le téléchargement a utilisé le proxy réseau de l'environnement. Les observations ont ensuite été rejouées dans l'adaptateur et enregistrées par le service. **Le transport Nim direct n'a pas atteint ces endpoints publics ici** : le client standard et le SDK épinglé ne reprennent pas automatiquement les variables de proxy. Le véritable chemin HTTP du binaire a été vérifié en loopback ; aucune réussite distante du binaire n'est revendiquée. Les URL, dates et empreintes des observations figurent dans [public_observations.json](../qa/providers_2026-12-23/public_observations.json).

## Reproduction

Après récupération des vendors épinglés et installation de Nim 2.4.2 :

```bash
NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1 bash scripts/test_providers.sh
NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1 nim c -r --parallelBuild:2 tests/service/test_agent_builder_safety.nim
NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1 nim c -r --parallelBuild:2 tests/project/test_m10_lotb_tooled_coder.nim
NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1 nim c -r --parallelBuild:2 tests/project/test_m11_etape4_budget_resume.nim
python3 scripts/m12_campaign.py --self-test
nim c -r --parallelBuild:2 tests/f0/test_contracts_purity.nim
```

Binaires utilisés pour le contrôle HTTP final :

```bash
nim c --parallelBuild:2 --hints:off --warnings:off --nimcache:build/nimcache-provider-cli -o:build/nimfactory_cli src/nimfactory_cli.nim
nim js -d:release --hints:off --warnings:off --nimcache:build/nimcache_studio_js -o:build/studio/client.js src/nimfactory/studio/client.nim
nim c --parallelBuild:2 --hints:off --warnings:off --nimcache:build/nimcache-provider-cli -o:build/nimfactory-studio src/nimfactory_studio.nim
```

| Artefact local | SHA-256 |
| --- | --- |
| CLI | `fc5b5605841bef5d8b462ec9b9e80443f2300538bc1694aa10ca0d9709b33c19` |
| Studio | `9b8ea643c80c66662ad090209366c339d4f9652aa6c7871008ac3594f735539e` |
| Client Studio | `08f0660c09ce6b04049605d4b574e802d06353ab8089a22e21febdf4ad6a4941` |

## Limites conservées

Ce lot ne qualifie aucun modèle sur une mission réelle et ne prouve pas un plafond monétaire global dur. Les tarifs restent des estimations, pas des factures. Le choix du modèle et les droits du compte restent explicites. Le runner M12 historique reste Ollama local + OpenAI ; sa déclaration local-only est désormais explicite. Il ne devient pas une campagne générale de qualification Cloud.

Sans catalogue présent ni explicitement configuré, les anciennes estimations exactes OpenAI/Gemini/Anthropic restent disponibles sur leurs endpoints publics d'origine, avec mention de fraîcheur non établie. Tout catalogue configuré désactive ce repli, même s'il est absent ou invalide. Un devis inconnu conserve la réserve d'admission historique de 50 000 micro-USD ; ce chiffre n'est pas un plafond de facturation.

Les serveurs distants exigent HTTPS ; le HTTP LAN n'est pas couvert. Le rendu navigateur n'a pas été vérifié localement faute de Chromium ; la projection HTTP et les ressources compilées l'ont été. Le choix fenêtre native/WebView reste un chantier distinct. Aucun changement de partage, de modèle d'abonnement, de vendor, ni aucune fusion de branche n'est réalisé par cette livraison.

## Complément de qualification — devis du faux broker natif

Le [premier run CI 51233987016](https://github.com/ThomasValbret/nimfactory/actions/runs/51233987016), au HEAD `df8c4c7efd85152fb0e5aedf385133ebc1933f49`, a révélé une fixture non adaptée à l'autorité tarifaire du broker : `ProbeBroker` ne fournissait pas de devis. La réserve inconnue de 50 000 micro-USD dépassait donc le plafond de 5 000 du scénario spécialiste avant son premier envoi.

La correction ajoute uniquement `ProbeBroker.quoteCost` à `tests/qualification/test_native_profiles_v1.nim`, avec le tarif synthétique de 5 micro-USD par inférence déjà porté par les réponses du faux broker. Aucune source du moteur, assertion historique ou limite budgétaire n'est modifiée. Le scénario de dépassement conserve son devis de 5, sa facture de 6 000, son plafond de 5 000 et zéro outil exécuté après le dépassement.

La suite native puis la vérification Python des cinq profils et des cinq témoins supplémentaires passent. Les preuves sont dans [native_profiles.log](../qa/providers_2026-12-23/native_profiles.log) et [native_profiles_verification.json](../qa/providers_2026-12-23/native_profiles_verification.json). Ce contrôle ciblé n'émet pas à lui seul un verrou de qualification complet : le nouveau HEAD reste soumis à la CI de la PR.

## Complément E2E — calcul local explicitement attesté

Le même premier run CI a signalé que `E2E-T1-FA5-001` attendait encore un coût nul du seul fait de son serveur Ollama loopback. La fixture déclare désormais `NIMFACTORY_LOCAL_ONLY=1`, puis restaure l'environnement. La note du broker conserve l'identifiant historique `provider_cost_microusd = 0` et précise `host-attested local-only`. Toutes les assertions historiques restent présentes ; trois assertions vérifient en plus le coût connu, son montant nul et cette provenance explicite.

Le cas ciblé, compilé et exécuté contre la CLI reconstruite, passe avec **11 assertions réussies, 0 échec et un code processus 0**. [e2e_local_outcome.json](../qa/providers_2026-12-23/e2e_local_outcome.json), [e2e_local_verification.log](../qa/providers_2026-12-23/e2e_local_verification.log) et [e2e_local_receipt.json](../qa/providers_2026-12-23/e2e_local_receipt.json) conservent le résultat, la base source et les empreintes exactes du test, de l'adaptateur et des deux binaires. Ce contrôle utilise uniquement un fournisseur simulé local, avec réseau distant et fichiers de clés désactivés : **aucune inférence réelle ni dépense fournisseur**. Il ne constitue pas un rejeu de toute la suite E2E ni une réussite de la nouvelle CI.

## Complément de qualification — CI et audits financiers

Le premier run CI a terminé avec **8 jobs de contrôle verts et 3 rouges** ; l'agrégateur est rouge. Les nouvelles suites providers et le shard Studio avec son contrôle Chromium ont réussi. Les trois échecs concernent le faux broker sans devis, l'attestation locale du E2E et le catalogue absent sur les endpoints des témoins de traces. Leurs corrections ne retirent ni n'affaiblissent aucune assertion historique. Les états du run sont conservés dans [first_ci_summary.json](../qa/providers_2026-12-23/first_ci_summary.json).

Le helper tarifaire de `test_objective_pipeline.nim` s'applique exclusivement aux deux blocs d'audit financier. Chacun reçoit un tarif synthétique explicitement lié à son endpoint exact, avec source de fixture et expiration. Le rejeu ciblé des blocs originaux `typedCaseThroughPlanPublication` et `nativeTraceR0b` passe avec les trois marqueurs attendus. Les contre-épreuves `lease_outcome_mismatch`, `planned_broker_missing`, `file_hash_mismatch` et `truncated_jsonl` restent présentes et réussissent. Les [empreintes de sélection](../qa/providers_2026-12-23/objective_trace_blocks_selection.json) et le [journal](../qa/providers_2026-12-23/objective_trace_blocks.log) identifient cette portée précise.

L'exécution locale préalable du fichier complet avait passé le premier audit puis échoué plus loin sur la compilation Go, aucun compilateur Go valide n'étant disponible dans son PATH. Elle n'est pas comptée comme une suite complète verte. **La CI sur le nouveau HEAD de la PR reste le contrôle complet requis** ; son état final doit être consulté sur [la PR #89](https://github.com/ThomasValbret/nimfactory/pull/89), sans déduire ce résultat des seuls replays ciblés.

La relecture a aussi identifié une limite opérationnelle du runner M12 historique : `clean_env` (`scripts/m12_campaign.py`, lignes 45–55) ne transmet pas le catalogue, la branche OpenAI (216–220) impose la gateway loopback sans tarif associé, puis l'audit et la projection des usages (253–254 et 302–306) exigent une trace complète. Ce chemin nécessite un catalogue vérifié lié à la gateway avant une qualification financière réelle. Cette limite est établie par lecture ; aucune campagne réelle n'a été exécutée et aucun tarif fictif ne doit y être réutilisé.

## Complément — admission des réparations de plan

Le second run [51237495821](https://github.com/ThomasValbret/nimfactory/actions/runs/51237495821), sur `7c843ec2ceb4c6aa33c8aa880d2c5ad82df34f0d`, a dépassé l'audit financier initial puis identifié une autre fixture sans devis connu : `formatRepairR6`, assertion ligne 943. Le moteur exige un coût connu pour autoriser cette réparation de format ; cette règle reste intacte. La relecture a trouvé la même dépendance dans le scénario de réparation du mapping et de la couverture du brief.

La correction raccorde exclusivement ces deux témoins au catalogue synthétique de leur endpoint exact. Les autres mocks gardent leur coût inconnu ; aucune source de production, limite de budget ou assertion n'est modifiée. Les douze fichiers précédents du shard moteur avaient déjà terminé dans ce run.

Le [rejeu local des régressions](../qa/providers_2026-12-23/objective_repair_regressions.log) termine avec le code 0 : réparation de format, réparation bornée de couverture, reprises après troncature, traces et refus après altération passent. Tous les blocs originaux du fichier ont été exécutés, sauf `compiledNimAndGoCases`, qui exige le compilateur Go absent du PATH local. Les [empreintes et la portée de sélection](../qa/providers_2026-12-23/objective_repair_selection.json) conservent cette exception ; le fichier source soumis à la CI garde ce bloc et toutes ses assertions.

Le second run a finalement terminé avec **10 jobs de contrôle verts et un seul rouge**, celui du scénario de réparation ci-dessus ; l’agrégateur est rouge par conséquence. Le E2E1 complet réussit ses 39 cas, dont les 11 assertions du témoin Ollama local corrigé. Studio réussit le contrôle Chromium réel. Aucun autre échec n’a été observé avant la préparation de ce dernier correctif.
