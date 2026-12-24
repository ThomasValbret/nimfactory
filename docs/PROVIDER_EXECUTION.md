# Configuration effective des exécutions fournisseur

Le lot 1a ajoute un contrat commun entre la configuration de l'hôte, `BrokerPort`
et les transports du SDK épinglé. Il conserve les options demandées, expose les
options effectives et décrit les adaptations nécessaires à leur traduction.
Le reçu obtenu décrit une admission de configuration : il ne qualifie pas un
modèle réel pour une mission du builder.

Cette page décrit le code du dépôt. Les identités de fournisseurs, endpoints,
catalogues et tarifs sont documentés dans [PROVIDERS.md](PROVIDERS.md). Le lot
ne crée ni second registre de modèles, ni nouvelle autorité de coût. Il ne
généralise pas le runner de campagne M12 et n'exécute aucune campagne réelle.

## Configuration globale et par rôle

Deux variables acceptent un objet JSON fermé :

| Variable | Portée |
| --- | --- |
| `NIMFACTORY_GENERATION_OPTIONS` | Options communes de l'hôte. |
| `NIMFACTORY_ROLE_<ROLE>_GENERATION_OPTIONS` | Surcharge champ par champ pour le rôle résolu, par exemple `NIMFACTORY_ROLE_PLANNER_GENERATION_OPTIONS`. |

Une surcharge ne remplace que les champs présents. Elle ne remplace pas tout
l'objet global. Une variable absente, vide ou constituée d'espaces n'ajoute
aucune option. Une variable non vide doit contenir un objet JSON valide ; les
clés inconnues, doublons et types invalides sont refusés.

La configuration par rôle rejoint `ModelBinding.generation`. Lors de la
résolution du fournisseur, ce binding prime sur la configuration globale. Les
options explicites de la requête, `BrokerRequestOptions.generation`, constituent
la dernière surcharge. Les anciennes options scalaires restent compatibles,
mais le contrat avec présence explicite doit être utilisé pour demander
exactement zéro ou faux.

`NIMFACTORY_REASONING_EFFORT` reste un alias de compatibilité : il n'est consulté
que si le JSON global ne contient pas `reasoning_effort`. Une valeur JSON
explicite, y compris `""`, peut donc neutraliser cet alias.

L'identité du fournisseur, le modèle et la base URL restent configurés par les
variables existantes `NIMFACTORY_PROVIDER`, `NIMFACTORY_MODEL`,
`NIMFACTORY_BASE_URL` et leurs variantes par rôle. Ils ne font pas partie de
l'objet JSON des options. Aucune clé d'API ne doit être placée dans cet objet.

### Présence, effacement et valeurs explicites

| Demande | Sens |
| --- | --- |
| Champ absent | Ne surcharge pas la valeur héritée. |
| `"temperature": 0` | Demande explicitement la température zéro. |
| `"force_json": false` | Désactive explicitement cette demande de mode JSON ; un schéma encore présent continue à demander un résultat structuré. |
| `"stop": []` | Efface les séquences d'arrêt héritées. |
| `"reasoning_effort": ""` | Efface l'effort hérité et demande son omission sur le transport. |
| `"tool_reasoning_effort": ""` | Effacement explicite de l'effort propre aux appels avec outils, y compris lors d'un changement de protocole. |
| `"response_schema": null` | Efface le schéma hérité et son `schema_name` hérité si la surcharge ne fournit pas elle-même un nom. |
| `"schema_name": ""` | Invalide : un nom présent doit être non vide. |

Un `schema_name` explicitement fourni avec `response_schema: null` est conservé
comme demande explicite, puis refusé à l'admission : le nom nécessite un schéma.
`null` n'est pas un mécanisme d'effacement général pour les autres champs.

Les options, schémas et séquences sont copiés lors de la résolution. Un appel
ne modifie pas les options de l'appelant ou celles d'un autre appel.

### Exemple sans appel de modèle

Ces affectations ne lancent aucune exécution. Le modèle et l'endpoint sont des
valeurs synthétiques. Le réseau distant et la lecture des clés sont désactivés.

```bash
export NIMFACTORY_ALLOW_NETWORK=0
export NIMFACTORY_DISABLE_KEYS_FILE=1
export NIMFACTORY_PROVIDER=openai-compatible
export NIMFACTORY_MODEL=synthetic-model
export NIMFACTORY_BASE_URL=http://127.0.0.1:19876/v1

export NIMFACTORY_GENERATION_OPTIONS='{"temperature":0.7,"top_p":0.8,"reasoning_effort":"high","stop":["END"],"max_retries":0}'
export NIMFACTORY_ROLE_PLANNER_GENERATION_OPTIONS='{"temperature":0,"reasoning_effort":"","stop":[]}'
```

Le rôle `planner` conserve ici `top_p: 0.8` et `max_retries: 0`, demande
`temperature: 0`, puis efface l'effort et les séquences d'arrêt hérités.

Un effacement de schéma se configure de la même façon :

```bash
export NIMFACTORY_GENERATION_OPTIONS='{"response_schema":{"type":"object","properties":{"answer":{"type":"string"}},"required":["answer"],"additionalProperties":false},"schema_name":"answer"}'
export NIMFACTORY_ROLE_PLANNER_GENERATION_OPTIONS='{"response_schema":null}'
```

Le nom `answer` ne survit pas à cet effacement. Pour enlever également une
demande `force_json` héritée, la surcharge doit préciser `"force_json": false`.

## Champs admis et limites du transport épinglé

Le contrat pur conserve les valeurs et leur présence. L'adaptateur applique
ensuite les contraintes d'exécution : une valeur représentable par le contrat
n'est pas nécessairement admissible pour un transport ou un appel donné.

| Champ JSON | Type | Admission et traduction |
| --- | --- | --- |
| `temperature` | Nombre fini, positif ou nul | Transmis sans remplacer un zéro explicite par un défaut. La compatibilité avec le modèle réel reste à vérifier. |
| `top_p` | Nombre fini dans `[0, 1]` | Traduit selon le protocole. |
| `max_output_tokens` | Entier | Doit être strictement positif à l'exécution et respecter le plafond du binding hôte. |
| `timeout_ms` | Entier | Doit être strictement positif à l'exécution ; ne peut pas augmenter un délai déjà admis par un profil direct. |
| `max_retries` | Entier | Seule la valeur `0` est admise. Une demande de retry automatique est refusée avant envoi. |
| `context_window` | Entier | Strictement positif ; le transport Ollama épinglé le traduit en `num_ctx`. Refus pour les autres protocoles. |
| `force_json` | Booléen | Demande un résultat structuré. La traduction native ou la validation côté consommateur est déclarée dans le reçu. |
| `use_max_completion_tokens` | Booléen | La valeur `true` exige le protocole compatible OpenAI. Une valeur explicite prime sur le choix automatique du nom de paramètre. |
| `reasoning_effort` | Chaîne | Le protocole OpenAI transmet l'effort. Ollama admet `none` pour exprimer `think: false`. Les autres efforts non vides non représentables sont refusés. |
| `tool_reasoning_effort` | Chaîne | Une valeur non vide exige le transport compatible OpenAI ; prime sur `reasoning_effort` lorsqu'un schéma d'outils est présent. |
| `schema_name` | Chaîne non vide | Nécessite un `response_schema` actif. |
| `stop` | Tableau de chaînes | Tableau explicite, y compris vide ; traduit dans les noms de champs du protocole. |
| `response_schema` | Objet ou `null` | Sous-ensemble de schéma décrit ci-dessous ; `null` demande l'effacement. |
| `final_normalization_profile` | Chaîne | `off` ou `json.fence/1`. Politique Factory, jamais champ envoyé comme tel au fournisseur. |

Les limites hôte et celles d'un profil déjà admis restent applicables. Une
option ne peut pas changer silencieusement le mode de résultat fixé par une
composition directe. Les demandes impossibles à représenter produisent un
refus tel que `generation_option_unsupported` avant l'appel fournisseur.

### Sous-ensemble de schéma contrôlé

Le lot n'annonce pas une implémentation complète de JSON Schema. L'admission
contrôle un sous-ensemble explicite que le validateur du SDK épinglé sait
évaluer : racine objet, types explicites avec possibilité de valeur nullable,
`properties`, `required`, `additionalProperties` booléen, `items` et `enum`.
Les annotations `title`, `description` et `$comment` sont admises.

Les autres mots-clés sont refusés avec `generation_option_unsupported` avant
envoi. Cela concerne notamment `$ref`, `pattern` et `oneOf` : les transmettre
sans disposer du contrôle correspondant donnerait une assurance erronée.
Le contrat pur sait conserver un objet de schéma ; cette admission sémantique
appartient à l'adaptateur d'exécution.

L'extraction de l'enveloppe passe d'abord par le SDK contre une simple forme
objet, puis Factory vérifie les bornes de parcours et la sûreté des conversions
numériques avant la validation du véritable schéma par le SDK. Les deux étapes
ont des reçus distincts. Un échec de la seconde restitue les arguments initiaux.
Le parcours est borné à 32 niveaux, 4 096 nœuds et 65 536 octets de texte ; un
flottant hors plage machine dans un champ entier est refusé avant conversion.

### Quatre protocoles, plusieurs identités de fournisseurs

| Protocole | Paramètre de sortie | Résultat structuré dans ce lot |
| --- | --- | --- |
| `openai` | `max_tokens` ou `max_completion_tokens` | Traduction native par le transport compatible ; les particularités d'un modèle restent non qualifiées. |
| `anthropic` | `max_tokens` | `consumer_json` : le SDK épinglé ajoute une instruction de schéma au message système ; Factory valide le résultat reçu. |
| `gemini` | `maxOutputTokens` | Traduction native avec les champs de génération du protocole. |
| `ollama` | `num_predict` | Traduction native lorsque la configuration l'admet ; pour le Cloud, `consumer_json` exige une composition directe admise. |

Les presets OpenRouter, Groq, Mistral, DeepSeek, Together, Fireworks, xAI,
LM Studio, llama.cpp et les endpoints génériques compatibles utilisent le
dialecte `openai` sans perdre leur identité de fournisseur. Ollama Cloud garde
son identité distincte et utilise le dialecte `ollama`.

`native_json` décrit le paramètre que le transport envoie, pas une preuve que
tous les modèles derrière cet endpoint le respecteront. `consumer_json`
déclare une validation après réception ; il ne revendique pas une contrainte
native du fournisseur. Une configuration Cloud ne reçoit pas un modèle choisi
implicitement par ce lot.

## Reçu de configuration et traçabilité

Le contrat `nimfactory.provider-execution/0.1` contient :

- `requested` : sélection et options demandées après résolution des priorités ;
- `effective` : sélection canonique, protocole, route, options, mode de sortie et
  nom exact du paramètre de plafond de sortie ; ou `null` en cas de refus avant
  résolution ;
- `capabilities` : décisions de capacité, caractère obligatoire, résolution et
  référence de preuve ;
- `adaptations` : identifiant, version, champ, valeurs avant/après et raison ;
- `admitted`, `reason` et une `fingerprint` du contenu canonique.

Le `requested` n'est pas une copie brute de chaque variable d'environnement.
Il représente la demande remise au resolver. Lorsqu'une sélection explicite du
binding est normalisée, les valeurs avant/après et l'adaptation `selection.*`
restent visibles. Une adaptation ne permet pas de substituer un autre modèle,
fournisseur ou endpoint à une sélection explicite.

Chaque changement d'option admis doit avoir une adaptation fidèle, y compris
l'ajout d'un défaut ou le retrait d'un champ. Le codec vérifie l'empreinte à la
lecture et refuse les champs inconnus. Le reçu n'embarque ni clé d'API, ni
en-tête d'authentification, ni contenu de prompt.

Une capacité de modèle sans preuve réelle reste `unknown` / `unverified`.
Elle peut être non obligatoire ; son absence de qualification ne rend pas tous
les fournisseurs inutilisables. Une capacité requise et inconnue ne peut en
revanche pas être déclarée satisfaite. Une preuve de traduction de transport
ne devient pas une preuve de comportement du modèle.

La `fingerprint` permet de rapprocher les représentations du reçu. Elle ne vaut
ni homologation live, ni preuve de livraison réussie, ni facture. Les reçus
d'exécution remontent dans `BrokerResponse.executionReceipt` puis, pour les
agents, dans `AgentResult.executionReceipts`. Les traces privées peuvent
conserver ces reçus avec les réponses correspondantes.

## Normalisation explicite, texte brut conservé

### Réponse finale

`final_normalization_profile` vaut effectivement `off` lorsqu'il est absent.
Avec un contrat de résultat structuré, `off` laisse les octets de représentation
inchangés et exige déjà un objet JSON strict conforme au schéma admis.

L'activation explicite `json.fence/1` peut retirer uniquement l'enveloppe
littérale ouvrant par ` ```json\n ` et fermant par ` \n``` `, sans modifier la
capture JSON intérieure. La capture doit passer le parseur strict et la
validation du schéma. Les règles plus larges du SDK, notamment
`git.terminal-lf`, ne sont pas activées par ce profil. La taille est bornée à
65 536 octets. Un objet JSON déjà valide peut rester inchangé.

La normalisation nécessite une demande de résultat structuré. Une enveloppe
non exacte, un JSON invalide ou un résultat hors schéma entraîne un refus de
résultat, sans réparation par un nouvel appel de modèle.

Le broker conserve `rawText` avant normalisation et `normalizedText` séparément,
après le masquage des secrets prévu par cette frontière. Le reçu
`nimfactory.provider-normalization/0.1` indique le profil, les règles appliquées,
l'acceptation, les tailles et les empreintes des deux représentations. Le relais
natif ne substitue le texte normalisé qu'avec un reçu accepté correspondant aux
deux textes. Un refus après réception ne supprime pas l'usage ou le coût connu.

Le verrou strict de qualification refuse aussi l'activation de cette nouvelle
normalisation finale (`profile_admission_denied`, motif
`normalization_profile_unqualified`). La composition historique ne porte pas
son option : elle ne peut donc pas la qualifier par simple correspondance de
profil, même avec un lock produit sur le même SHA. Le mode candidat explicite
permet les témoins nécessaires sans fabriquer une homologation.

Exemple de configuration seulement, sans envoi :

```bash
export NIMFACTORY_GENERATION_OPTIONS='{"force_json":true,"max_retries":0,"final_normalization_profile":"json.fence/1"}'
```

### Arguments d'outils natifs

La normalisation d'arguments d'outils est une activation indépendante :
`AgentSpec.toolNormalizationProfile`. La chaîne vide la désactive ; le seul
profil candidat reconnu est `json.fence/1`. Elle s'applique à des appels
d'outils structurés déjà décodés, sans transformer un exemple textuel en appel
exécutable.

Le reçu `nimfactory.native-tool-normalization/0.1` conserve les décisions du
journal et les arguments avant/après de la session. Le profil reste
`homologated: false`. **Sous le verrou strict de qualification, cette nouvelle
normalisation est refusée avant invocation du broker** avec
`normalization_profile_unqualified` : un reçu de profil historique n'autorise
pas une transformation supplémentaire. Un profil de normalisation inconnu est
également refusé. Ce lot ne contourne pas ce verrou.

## Usage, coût et nombre d'appels

`nimfactory.provider-usage/0.1` conserve les compteurs effectivement présents.
Une entrée absente n'est pas un zéro rapporté. L'estimation par tokens exige
les compteurs d'entrée **et** de sortie ; entrée seule, sortie seule, total
seul ou usage absent laissent le coût `unknown`. Des compteurs explicites tous
deux à zéro restent des valeurs observées. L'attestation locale explicite
décrite dans [PROVIDERS.md](PROVIDERS.md) constitue un cas distinct de la mesure
d'usage distante.

Ces bits de présence décrivent chaque réponse broker et son relais SDK. Le
résumé historique `agentResultToProvider` dans
[coder_step.nim](../src/nimfactory/project/coder_step.nim) déduit encore
`usageReported` de totaux strictement positifs : il ne permet donc pas, seul,
de distinguer un zéro rapporté d'une absence. Une campagne doit lire les reçus
par invocation, sans reconstruire cette présence depuis ce résumé. Cette
limite du résumé n'autorise pas le broker à chiffrer un usage incomplet.

Le tarif applicable, sa fraîcheur et l'identité exacte de l'endpoint restent
nécessaires pour une estimation connue. Le lot ne convertit pas cette
estimation en facture ou en plafond dur. Une réponse rejetée pour son format
reste une réponse reçue, potentiellement facturable ; son usage est traité
avant de propager le refus.

Chaque invocation admise de `BrokerPort` effectue **un seul appel `generate`
avec les options propres à cette requête**, sans agent intermédiaire caché ni
retry automatique du SDK. Cela ne limite pas une boucle d'agent entière à un
seul tour : ses demandes successives demeurent des tentatives distinctes.
Une perte de transport après envoi reste une tentative d'issue et de coût
inconnus ; elle ne provoque pas un nouvel envoi automatique.

Un refus démontré avant envoi peut rapporter un coût fournisseur nul pour cette
tentative. Ce cas ne doit pas être confondu avec une tentative envoyée d'issue
inconnue. Une demande de plafond physique `sendRegistry.maxPosts` du SDK est
refusée dans le relais natif tant que cette frontière ne peut pas l'attester.

Le pin NimAgentLibrary reste
`7c8ce9233034fec7aa9743d30cd2a341a764c23a` ;
[SOURCE_REVISION](../SOURCE_REVISION) fait autorité. Les adaptations sont dans
Factory, sans modification de `vendor/`.

## Vérification hors ligne

Le point d'entrée de régression est
[scripts/test_providers.sh](../scripts/test_providers.sh). Il désactive le
réseau fournisseur distant et la lecture des clés. Les témoins de transport
emploient des serveurs HTTP de boucle locale et des réponses synthétiques ;
ils n'appellent aucun modèle réel.

| Témoin | Ce qu'il contrôle |
| --- | --- |
| [test_provider_execution.nim](../tests/f0/test_provider_execution.nim) | Contrat pur, présence, copies, effacements, adaptations, sélections et empreintes. |
| [test_provider_execution_wire.py](../tests/f0/test_provider_execution_wire.py) | Consommateur indépendant des cinq fixtures partagées et de leurs empreintes ; les fixtures négatives restent distinguées. |
| [test_generation_configuration.nim](../tests/service/test_generation_configuration.nim) | Priorités globales/par rôle, valeurs explicites, sérialisation des bindings et refus des options inconnues. |
| [test_provider_execution.nim](../tests/service/test_provider_execution.nim) | Témoins noirs `BrokerPort` vers HTTP synthétique : température zéro, présence partielle des usages et perte après envoi. |
| [test_native_provider_execution.nim](../tests/service/test_native_provider_execution.nim) | Relais SDK natif, absence de mutation partagée, reçus, normalisation finale et d'outils, verrou strict et comptabilité d'un refus après réponse. |
| [test_structured_schema_admission.nim](../tests/service/test_structured_schema_admission.nim) | Sous-ensemble admis, contraintes non contrôlées refusées, profondeur/taille, conversions numériques et normalisation en deux étapes. |
| [test_provider_trace.py](../tests/service/test_provider_trace.py) | Détection des fichiers de reçus altérés, absents ou sans empreinte ; lecture des anciennes captures. |

Les tests de pureté et leur consommateur Python peuvent être exécutés sans
SDK utilisable :

```bash
nim c -r --noNimblePath \
  -d:nimagentSrc=/nonexistent -d:nimgraphSrc=/nonexistent \
  --path:src tests/f0/test_provider_execution.nim
python3 tests/f0/test_provider_execution_wire.py
```

Ces témoins établissent le comportement du contrat et des adaptateurs sur des
cas déterministes. Ils n'établissent ni la disponibilité commerciale d'un
modèle, ni sa qualité sur une mission inconnue, ni l'homologation d'une campagne
multi-fournisseurs.
