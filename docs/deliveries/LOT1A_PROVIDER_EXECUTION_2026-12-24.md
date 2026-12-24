# Lot 1a — Configuration effective et adaptations des modèles

Le lot 1a fournit une frontière commune de génération, des reçus demandés/effectifs et des adaptations explicites. Le runner universel du lot 1b reste à réaliser. Aucune campagne réelle de modèles n'a été exécutée.

## Identité du candidat

| Élément | Valeur |
| --- | --- |
| Base fusionnée | `552b6b2bc758c35c1159d7023664b405b4b057c9` — PR #89 |
| Source publiée | [`ef06feef396bc2cfd2cc805d1b09a3b78649c434`](https://github.com/ThomasValbret/nimfactory/commit/ef06feef396bc2cfd2cc805d1b09a3b78649c434) |
| Source exécutée localement | `2fae523442beab5c8fb8bd7c5bac08a093761767` |
| Arbre Git identique des deux sources | `3b7d6560dd8dc8a76bf9eab7c118c75f2bb5cc49` |
| Nim utilisé | 2.4.2, compilateur `b27dcb4f70883978e984e427cc24b64eeb7c875f` |
| NimAgentLibrary | `7c8ce9233034fec7aa9743d30cd2a341a764c23a` |
| nimgraph | `ea802b771f04369fd9227ddc15984e25f15f5a81` |
| Dépendances | Pins inchangés ; deux arbres vendor propres |

La publication utilise l'API Git de GitHub. Le SHA du commit publié diffère donc du commit local, mais leurs arbres Git sont strictement identiques. Le [manifeste](../qa/lot1a_2026-12-24/source-manifest.json) donne aussi l'empreinte SHA-256 de chacun des 31 fichiers du candidat modifiés par rapport à la base. Les pièces de preuve ajoutées après cette source ne changent pas le code exécuté.

Le [reçu structuré](../qa/lot1a_2026-12-24/receipt.json) conserve les commandes, les suites, les empreintes des exécutables et des journaux, les pins et les limites. La CI de la PR est une vérification distincte ; son état final doit être lu sur le run associé au HEAD de la PR.

## Défauts reproduits et corrigés

Le [commit rouge](https://github.com/ThomasValbret/nimfactory/commit/96226efefd0fb6f7db4f3594d90b5f0ffc9435a0) ajoute seulement le témoin initial à la base. Son arbre `a40f3d1d94fbff450b0656f8f3d2ba3deaf98ec1` est identique à celui du commit local exécuté `160af7ec1c76a047758dca12f2115b5dc4f75ff1`.

Le [journal rouge](../qa/lot1a_2026-12-24/baseline-red.log) montre deux échecs : la température zéro disparaît ou devient un défaut sur les transports ; des usages ne contenant qu'une partie des compteurs permettent pourtant un coût calculé. Le témoin d'une perte de connexion après envoi était déjà vert : il est conservé comme régression, sans prétendre avoir corrigé ce comportement antérieur.

Les contre-épreuves développées pendant l'intégration ont également détecté des effacements incomplets d'options et l'acceptation d'un mot-clé de schéma ignoré par le SDK. Leurs journaux sont conservés comme diagnostics intermédiaires, distincts du témoin de base : [effacements](../qa/lot1a_2026-12-24/clear-overrides-red.log), [schéma non contrôlé](../qa/lot1a_2026-12-24/schema-subset-red.log). Le [témoin final HTTP](../qa/lot1a_2026-12-24/wire-final.log) passe sur les quatre protocoles.

## Comportement livré

- **Configuration avec présence explicite.** `ModelBinding.generation` et `BrokerRequestOptions.generation` distinguent l'absence de zéro, de faux, d'une liste vide et d'un schéma explicitement effacé. La configuration globale et celle des rôles se composent champ par champ. Effacer un schéma efface son nom hérité.
- **Reçus contrôlés.** `nimfactory.provider-execution/0.1` conserve la sélection demandée, la sélection canonique, les options effectives, les capacités et chaque adaptation versionnée. La lecture vérifie l'empreinte et refuse les substitutions silencieuses de fournisseur, modèle ou endpoint. Les capacités réelles du modèle restent non qualifiées.
- **Un chemin de génération.** L'adaptateur transmet un snapshot d'options au SDK, sans agent intermédiaire ni retry caché. Le relais natif conserve les limites hôte et de profil, les modifications de paramètres et les reçus de chaque invocation. Les autorités BrokerPort et BudgetLedger restent inchangées.
- **Format vérifié après réception.** Le reçu distingue JSON natif et JSON contrôlé par le consommateur. Les contraintes que le SDK épinglé ignore sont refusées avant envoi. Le sous-ensemble admis et les bornes sont décrits dans [PROVIDER_EXECUTION.md](../PROVIDER_EXECUTION.md).
- **Normalisation déterministe et facultative.** `json.fence/1` peut retirer une enveloppe exacte. Extraction et validation du schéma ont des reçus distincts ; les représentations brutes restent disponibles. Les deux voies, directe et native, exigent le reçu avant de substituer le texte normalisé. Les nouvelles normalisations sont refusées sous le verrou strict existant tant qu'elles ne disposent pas d'une qualification appropriée.
- **Coût et issues inconnues.** Un compteur absent ne devient pas un zéro rapporté. Une réponse reçue mais rejetée par le validateur garde son usage et son coût connu. Une perte de transport après un envoi ne provoque aucune nouvelle tentative automatique. Un refus prouvé avant envoi libère la réserve.
- **Traces.** Les captures broker contiennent configuration, normalisation et présence des usages. Les captures natives conservent les reçus de configuration et les paires d'arguments ; l'auditeur vérifie les empreintes des nouveaux fichiers.

Une fixture historique de `test_broker_gemini_pricing.nim` renvoyait une chaîne simple même lorsqu'elle observait une demande JSON. Elle renvoie désormais un objet JSON pour ce mode. Les assertions sur le contenu, les coûts, les plafonds et le nombre de POST sont conservées ; les requêtes de texte simple gardent leur réponse historique exacte.

## Vérifications exécutées

Le passage intégré sur l'arbre source ci-dessus se termine par `NF_PROVIDER_TESTS_OK suites=12 inference_spend=0` : [journal complet](../qa/lot1a_2026-12-24/providers-final.log).

| Vérification | Résultat |
| --- | --- |
| 12 suites Nim du script fournisseurs | Sortie 0 ; 126 cas nommés réussis, aucun cas nommé échoué, plus les assertions historiques du banc Gemini/pricing |
| Nouveau contrat pur | 18 cas réussis |
| Configuration et voie directe | 8 cas réussis |
| Requêtes et réponses HTTP des quatre protocoles | 12 cas réussis |
| Relais natif avec le véritable SDK épinglé | 21 cas réussis |
| Admission des schémas et normalisation bornée | 16 cas réussis |
| Consommateur Python indépendant | 5 fixtures, dont les refus attendus, vérifiées |
| Intégrité des fichiers de traces | 5 tests Python réussis |
| Contrats compilés sans SDK ni nimgraph utilisables | Sortie 0, chemins explicitement inexistants |

La suite Wave A a également terminé avec 21 programmes réussis et pins vérifiés pendant l'intégration : [journal](../qa/lot1a_2026-12-24/wave-a.log). Ce passage complémentaire a précédé les dernières modifications de l'adaptateur et de la classification des refus ; il n'est pas présenté comme une qualification complète du dernier candidat. La CI complète refait les contrôles de fondation et de profils sur le HEAD publié.

Le lancement local de `nimble testf0` n'a pas démarré les tests : son accès à l'index de paquets a reçu HTTP 502. Ce blocage est [consigné](../qa/lot1a_2026-12-24/nimble-index-blocked.log), sans le convertir en réussite. Les programmes de contrat ont été exécutés directement ; la CI installe le SDK épinglé avant d'utiliser ce wrapper.

## Rejouer sans inférence

Avec Nim 2.4.2 et les dépendances épinglées présentes :

```bash
NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1 bash scripts/test_providers.sh
nim c -r --noNimblePath -d:nimagentSrc=/nonexistent -d:nimgraphSrc=/nonexistent \
  --path:src tests/f0/test_provider_execution.nim
python3 tests/f0/test_provider_execution_wire.py
```

Les tests HTTP utilisent des serveurs de boucle locale, des clés factices et des tarifs synthétiques. Aucun modèle distant n'a été appelé. Dépense d'inférence de ce lot : **0 EUR** ; enveloppe Ollama Cloud consommée : **0 sur 10 EUR**.

## Limites et suite

Le lot 1b doit encore remplacer la sélection spécialisée du runner par le registre et les mêmes autorités du moteur, puis raccorder admission et rapprochement financier. Ce lot ne prétend ni qualifier tous les modèles du catalogue, ni garantir une facture plafonnée par le fournisseur, ni établir la réussite d'une mission inconnue.

Le verrou de profils reste celui du produit existant ; le lot ne le transforme pas en une qualification réelle de chaque tuple fournisseur–endpoint–modèle–paramètres. Ses nouvelles transformations facultatives sont refusées sous ce verrou. La normalisation n'est jamais un verdict métier.

Le résumé natif historique `agentResultToProvider` déduit encore `usageReported` de totaux positifs. Pour distinguer un zéro mesuré d'un usage absent, une campagne doit utiliser les reçus par invocation et les traces, pas ce seul résumé. Ce défaut de projection n'autorise aucun chiffrage d'usage incomplet à la frontière broker.
