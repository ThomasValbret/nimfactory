# Fournisseurs, modèles et tarifs

Sources officielles consultées le **23 décembre 2026**. Cette documentation décrit le catalogue et la configuration des fournisseurs ; elle ne constitue pas un reçu d'homologation d'une mission réelle.

NimFactory sépare l'identité du fournisseur qui facture, le protocole de transport, les modèles observés et les tarifs utilisables. Un modèle présent dans un catalogue n'est pas nécessairement accessible à une clé donnée, compatible avec tous les paramètres ou qualifié pour un rôle du builder. Un transport compatible OpenAI ne rend pas les tarifs, les limites ou les capacités identiques à ceux d'OpenAI.

Le [contrat d'exécution des fournisseurs](PROVIDER_EXECUTION.md) décrit les options de génération par rôle, les reçus demandés/effectifs, les adaptations, la normalisation explicite et leurs limites dans le lot 1a.

## Consulter les métadonnées avant toute exécution

Les commandes suivantes ne construisent pas d'agent et n'appellent aucune génération de modèle. `models`, `prices` et `refresh` effectuent des lectures HTTP de métadonnées ; certains fournisseurs exigent une clé pour ces lectures. `refresh` et `import` écrivent le catalogue local.

Dans les exemples, `nimfactory` désigne le binaire `build/nimfactory_cli` produit dans ce dépôt, ou son nom d'installation.

```bash
nimfactory providers list
nimfactory providers models --provider ollama-cloud
nimfactory providers prices --provider ollama-cloud
nimfactory providers refresh --provider ollama-cloud
nimfactory providers inspect --provider ollama-cloud
```

| Commande | Effet |
| --- | --- |
| `providers list` | Liste les presets, leurs paramètres et les sources de prix, puis indique la sélection active et le chemin du catalogue. |
| `providers models --provider ID` | Interroge le catalogue de modèles sans demander la récupération des prix et sans enregistrer le résultat. |
| `providers prices --provider ID` | Interroge les modèles et les sources de prix prises en charge ; affiche aussi les prix inconnus et leurs raisons. N'enregistre pas le résultat. |
| `providers refresh --provider ID` | Récupère modèles et prix pris en charge puis enregistre le snapshot du fournisseur dans le catalogue local. |
| `providers inspect [--provider ID]` | Lit le catalogue local et projette la validité des prix à l'instant de consultation, sans réseau. |
| `providers import --input PATH` | Valide et fusionne un snapshot JSON local dans le catalogue. L'import n'effectue pas lui-même la vérification commerciale de la source. |

Les options communes sont `--provider`, `--base-url`, `--catalog` et `--input`, selon l'action. Ces options appartiennent aux commandes `providers` ; elles ne configurent pas à elles seules les rôles d'une commande `project`.

Par défaut, le catalogue est `./.nimfactory/provider-catalog.json`, relativement au répertoire courant. `NIMFACTORY_PROVIDER_CATALOG` permet de choisir un chemin partagé par la configuration du moteur et les vues du catalogue. `--catalog PATH` remplace le chemin pour la commande de métadonnées concernée. Pour réutiliser ce fichier lors d'une autre commande, configurer aussi `NIMFACTORY_PROVIDER_CATALOG`.

```bash
nimfactory providers models --provider openrouter
nimfactory providers prices --provider openrouter
nimfactory providers inspect --catalog ./catalogue-fourni.json
nimfactory providers import --input ./snapshot-tarifs-verifie.json
```

Un endpoint personnalisé peut être consulté explicitement :

```bash
nimfactory providers models \
  --provider openai-compatible \
  --base-url https://votre-endpoint.example/v1
```

L'URL ci-dessus est un exemple à remplacer par l'endpoint de l'opérateur. Aucun tarif OpenAI ne doit être appliqué automatiquement à cet endpoint sur la seule base du nom de ses modèles.

## Configurer Ollama Cloud

Le preset `ollama-cloud` utilise la base `https://ollama.com`, la découverte native `GET /api/tags` et le protocole Ollama. Le SDK épinglé utilise `POST /api/chat` pour une génération native non stream et accepte une clé Bearer. La base ne doit pas recevoir un second préfixe `/api` ou `/v1` lors de son assemblage.

La configuration d'une exécution repose sur :

- `NIMFACTORY_PROVIDER=ollama-cloud` ;
- `NIMFACTORY_MODEL`, contenant **l'identifiant exact d'un modèle découvert et choisi par l'opérateur** ;
- `OLLAMA_API_KEY`, résolu en mémoire depuis l'environnement ou le mécanisme `.keys` existant ;
- éventuellement `NIMFACTORY_PROVIDER_CATALOG`, si le catalogue n'est pas au chemin par défaut.

Les clés ne doivent figurer ni dans le catalogue, ni dans une URL, ni dans un reçu. Aucun modèle Cloud n'est choisi implicitement. Une sélection explicite du fournisseur sans modèle exact ne constitue pas une configuration complète.

`OLLAMA_CLOUD_API_KEY` est également accepté comme alias de clé ; `OLLAMA_API_KEY` reste prioritaire si les deux sont présents.

Les variables propres à un rôle ont la forme `NIMFACTORY_ROLE_<ROLE>_PROVIDER`, `NIMFACTORY_ROLE_<ROLE>_MODEL` et `NIMFACTORY_ROLE_<ROLE>_BASE_URL`, par exemple `NIMFACTORY_ROLE_PLANNER_MODEL`. La résolution conserve la priorité champ par champ : rôle, configuration globale, variables du fournisseur, puis éventuels défauts historiques autorisés. Vérifier la sélection effective lorsqu'une ancienne configuration par rôle est encore présente.

Le fichier `.keys` utilise des lignes `NOM=valeur` ; les guillemets simples ou doubles et le préfixe `export` sont acceptés par le lecteur existant. L'environnement prime sur le fichier. Les nouveaux fournisseurs exigent un nom de variable explicite pour éviter d'attribuer une clé au mauvais service. `NIMFACTORY_KEYS_FILE` permet de choisir le fichier et `NIMFACTORY_DISABLE_KEYS_FILE=1` en désactive la lecture. Cette configuration ne doit pas être copiée dans un catalogue destiné au partage.

Le catalogue Cloud `/api/tags` est documenté et a pu être consulté publiquement lors de la recherche. `/v1/models` existe également, mais le catalogue natif fournit les noms, digests et capacités sans dépendre du format de découverte OpenAI. La documentation Ollama indique actuellement que les modèles Cloud ne prennent pas en charge les structured outputs : demander un résultat JSON dans le prompt et le contrôler côté consommateur n'équivaut pas à une contrainte JSON native garantie.

Les endpoints distants exigent HTTPS dans ce lot ; les serveurs LAN en HTTP ne sont pas couverts. Les adresses de boucle locale HTTP restent acceptées.

Un serveur Ollama sur une adresse locale peut transmettre une requête au Cloud. Le nom du protocole ou une adresse loopback ne suffit donc pas à établir un coût nul.

`NIMFACTORY_LOCAL_ONLY=1` constitue une déclaration explicite d'exploitation locale pour la politique de coût ; une configuration Cloud contradictoire doit être refusée. Cette déclaration ne mesure ni l'électricité ni le coût de la machine.

Sources : [catalogue natif](https://docs.ollama.com/api/tags), [catalogue compatible OpenAI](https://docs.ollama.com/api/openai-models), [authentification](https://docs.ollama.com/api/authentication), [Cloud et limites](https://docs.ollama.com/cloud).

## Matrice des fournisseurs

Les bases ci-dessous sont celles des presets. Les chemins de découverte sont des lectures de métadonnées, indépendantes du chemin d'inférence. Les clés des services distants sont généralement transmises en Bearer ; Anthropic et Gemini conservent leurs mécanismes spécifiques.

| Identifiant | Base et découverte des modèles | Authentification / pagination | Prix récupérés par ce lot |
| --- | --- | --- | --- |
| `ollama-cloud` | `https://ollama.com` ; `/api/tags` | Catalogue public ; clé `OLLAMA_API_KEY` pour le Cloud authentifié | Lecture du HTML officiel Ollama, tarifs ordinaires hors remise Off-Peak, correspondance d'identifiant exacte seulement. |
| `openrouter` | `https://openrouter.ai/api/v1` ; `/models` | Catalogue public ; `OPENROUTER_API_KEY` pour les appels authentifiés ; pagination par `offset` | Prix JSON de l'API officielle, sous les limites décrites ci-dessous. |
| `xai` | `https://api.grok.com/v1` ; `/language-models` | `XAI_API_KEY` | Prix JSON de l'API officielle et unités propres à xAI. |
| `openai` | `https://api.openai.com/v1` ; `/models` | `OPENAI_API_KEY` ; pagination `after` lorsqu'annoncée | Snapshot vérifié importé ; la liste des modèles ne contient pas les tarifs. |
| `anthropic` | `https://api.anthropic.com/v1` ; `/models` | `ANTHROPIC_API_KEY`, en-tête `anthropic-version` ; `after_id` | Snapshot vérifié importé. |
| `gemini` | `https://generativelanguage.googleapis.com/v1beta` ; `/models` | `GEMINI_API_KEY`, alias `GOOGLE_API_KEY` ; `pageToken` | Snapshot vérifié importé pour Gemini Developer API. |
| `groq` | `https://api.groq.com/openai/v1` ; `/models` | `GROQ_API_KEY` | Snapshot vérifié importé. |
| `mistral` | `https://api.mistral.ai/v1` ; `/models` | `MISTRAL_API_KEY` | Snapshot vérifié importé ; l'API admin de prix n'est pas interrogée avec une clé d'inférence. |
| `deepseek` | `https://api.deepseek.com` ; `/models` | `DEEPSEEK_API_KEY` | Snapshot vérifié importé, en tenant compte des plages de pointe/heures creuses. |
| `together` | `https://api.together.ai/v1` ; `/models` | `TOGETHER_API_KEY` | Snapshot vérifié importé ; région et unité doivent correspondre à l'endpoint. |
| `fireworks` | Inférence : `https://api.fireworks.ai/inference/v1` ; découverte : `https://api.fireworks.ai/v1/accounts/fireworks/models` | `FIREWORKS_API_KEY` ; `pageToken`, pages de 200 modèles au maximum | Snapshot vérifié importé ; catalogue public du compte `fireworks`. |
| `ollama` | `http://localhost:11434` ; `/api/tags` | Auth facultative selon déploiement | Coût local inconnu tant que la politique d'exploitation ne l'établit pas. |
| `lmstudio` | `http://localhost:1234/v1` ; `/models` | `LMSTUDIO_API_KEY` si le serveur exige une clé | Coût local inconnu ; aucune facturation universelle attachée au protocole. |
| `llamacpp` | `http://localhost:8080/v1` ; `/models` | `LLAMACPP_API_KEY` si le serveur exige une clé | Coût local inconnu. |
| `openai-compatible` | Base configurée explicitement ; `/models` si l'endpoint l'implémente | `OPENAI_COMPATIBLE_API_KEY` selon déploiement | Snapshot vérifié propre à cet endpoint ; aucun prix fournisseur inféré du nom du modèle. |

### Récupération automatique des tarifs

**Ollama Cloud.** La source est [la page tarifaire officielle](https://ollama.com/pricing), dont le HTML a été inspecté pour ce lot. Le lecteur ne suppose pas de remise Off-Peak et n'associe pas une famille commerciale à un modèle par préfixe ou approximation. Une ligne non reconnue, une unité non comprise ou un identifiant sans correspondance exacte laisse le prix inconnu. L'évolution de la structure HTML peut donc réduire la couverture sans autoriser l'invention d'un prix. Les forfaits et crédits de compte ne transforment pas le tarif de consommation en facture par tentative.

**OpenRouter.** [L'API modèles](https://openrouter.ai/docs/api_reference/models) expose des prix sous forme de chaînes décimales en USD par token pour l'entrée et la sortie. Une valeur négative telle que `-1` désigne une tarification dynamique et ne constitue pas un tarif utilisable. Les coûts de requête, d'image, de recherche ou d'autres modalités ne doivent pas disparaître lors de la normalisation. Un prix de catalogue ne garantit pas le prix du backend finalement sélectionné par le routeur. Les remises de cache, les variantes gratuites et les frais de crédit ont des conditions distinctes.

**xAI.** [L'API language-models](https://docs.grok.com/developers/rest-api-reference/inference/models) publie des prix entiers en **centimes USD pour 100 millions de tokens**. Il faut donc convertir l'unité, conserver les seuils de contexte long et interpréter un prix de contexte long à zéro comme le recours au tarif standard, conformément au contrat fournisseur. La source actuelle documente `api.grok.com` ; la configuration ne doit pas rediriger silencieusement une clé vers une autre origine.

### Sources officielles nécessitant un snapshot vérifié

La présence d'une URL tarifaire dans `providers list` ne signifie pas que son contenu est automatiquement extrait. Pour les fournisseurs suivants, ce lot conserve un import explicite de snapshot vérifié :

| Fournisseur | Modèles / protocole | Source tarifaire et limites |
| --- | --- | --- |
| OpenAI | [Models API](https://developers.openai.com/api/reference/resources/models/methods/list) | [Tarifs](https://developers.openai.com/api/docs/pricing) : cache, contexte et tier de service. |
| Anthropic | [Models API](https://platform.claude.com/docs/en/api/models/list) | [Tarifs](https://platform.claude.com/docs/en/about-claude/pricing) : entrée, sortie, lecture et écritures de cache distinctes. |
| Gemini | [Models API](https://aistudio.google.com/api-reference/models/list-models) | [Tarifs Developer API](https://aistudio.google.com/docs/pricing) : tiers, modalités, cache et contexte. Les SKU Vertex AI ne sont pas interchangeables. |
| Groq | [Modèles](https://console.groq.com/docs/models), [compatibilité](https://console.groq.com/docs/openai) | [Tarifs](https://groq.com/pricing) ; les offres « Contact Sales » restent inconnues sans conditions applicables. |
| Mistral | [Models API](https://docs.mistral.ai/api/endpoint/models) | [Tarifs](https://docs.mistral.ai/inference/pricing). [GET `/v1/admin/usage`](https://docs.mistral.ai/api/endpoint/beta/admin/billing) expose aussi des prix, avec une clé admin et un rapprochement de métriques, région et tier qui ne sont pas implémentés ici. |
| DeepSeek | [Models API](https://api-docs.deepseek.com/api/list-models/), [base officielle](https://api-docs.deepseek.com/) | [Tarifs](https://api-docs.deepseek.com/quick_start/pricing/) : cache hit/miss, sortie et horaires. |
| Together | [Compatibilité et GET `/v1/models`](https://docs.together.ai/docs/inference/openai-compatibility) | [Modèles et tarifs](https://docs.together.ai/docs/serverless/models). L'ancien SDK comporte des champs `pricing`, mais leur contrat actuel et leurs unités ne sont pas assimilés ici à un devis vérifié. L'endpoint US possède une tarification différente. |
| Fireworks | [ListModels](https://docs.fireworks.ai/api-reference/list-models) | [Tarifs serverless](https://docs.fireworks.ai/serverless/pricing). Le [schéma officiel](https://docs.fireworks.ai/api-reference/list-models.md) décrit des SKU calculés par `ListServerlessModels` ; leur présence dans un schéma partagé ne garantit pas leur retour par `ListModels`. |
| LM Studio / llama.cpp | [LM Studio modèles](https://lmstudio.ai/docs/developer/openai-compat/models), [authentification](https://lmstudio.ai/docs/developer/core/authentication), [llama.cpp serveur](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md) | La politique de coût dépend du déploiement, de l'hébergement et d'une éventuelle délégation. |

## Format, provenance et validité du catalogue

Le contrat est `nimfactory.provider-catalog/0.1`. Chaque modèle porte son fournisseur, son identifiant exact, sa `base_url`, sa source, une date d'observation et une expiration UTC. Le prix a sa propre source et sa propre fenêtre de validité. Une observation expirée, future, ambiguë ou liée à un autre endpoint n'est pas un devis utilisable.

Les tarifs normalisés sont des **chaînes d'entiers en micro-USD par million de tokens**, sous l'unité `microusd_per_million_tokens`. Cette unité est différente du coût total d'une tentative, exprimé en micro-USD. Le calcul utilise les comptes de tokens applicables et arrondit le total vers le haut au micro-USD, sans calcul monétaire en flottants.

Un snapshot importé doit être vérifié avant son import : identifiant exact, endpoint, devise, unité, source officielle, date, conditions commerciales et dimensions de facturation prises en charge. La validation JSON contrôle le contrat et les types ; elle ne certifie pas qu'un montant saisi est le tarif réellement facturé. Le champ `verification_ref`, lorsqu'il est fourni, permet de rattacher le snapshot à sa preuve de vérification. Les secrets ne font pas partie de cette preuve.

L'état `unknown` est distinct d'un tarif nul. Il ne contient pas de taux utilisables. Un rafraîchissement du catalogue des modèles ne suffit pas à rendre connu un tarif manquant. `inspect` affiche le statut effectif au moment de la lecture ; la découverte réussie d'un modèle ne démontre ni sa disponibilité pour une mission ni sa qualification.

## Estimation, facture et plafond budgétaire

Un tarif connu et des tokens mesurés permettent une **estimation**. Une **facture** ou un coût rapporté par le fournisseur est une observation différente. Une **réservation dans BudgetLedger** représente l'admission d'une tentative selon les limites connues ; elle ne crée pas une garantie de plafond dur chez un fournisseur distant.

**Compatibilité historique.** En l'absence de tout catalogue configuré ou présent, le broker conserve les anciennes estimations exactes OpenAI, Gemini et Anthropic, uniquement sur leur endpoint public d'origine. Le reçu indique que la fraîcheur de cette référence n'est pas établie. Ces valeurs ne proviennent pas de la découverte actuelle. Dès qu'un catalogue est présent ou explicitement configuré, cette solution de repli est désactivée : fichier absent, invalide ou tarif périmé donnent un coût inconnu. Si le broker ne peut pas produire de devis, le moteur conserve sa réservation d'admission historique de 50 000 micro-USD ; ce montant ne borne pas la facture du fournisseur.

Cette distinction a des conséquences concrètes :

- Chez xAI, [`max_completion_tokens`](https://docs.grok.com/developers/rest-api-reference/inference/chat-completions) borne la sortie visible, mais exclut le raisonnement et les appels de fonctions. Ce seul paramètre ne borne pas le coût total.
- Chez Groq, [`max_completion_tokens`](https://console.groq.com/docs/api-reference) remplace `max_tokens`, déprécié. Les [structured outputs](https://console.groq.com/docs/structured-outputs) ont des restrictions par modèle ; ils ne sont pas une capacité universelle du transport.
- [Fireworks](https://docs.fireworks.ai/tools-sdks/openai-compatibility) peut réduire automatiquement `max_tokens` pour tenir dans le contexte ; [DeepSeek](https://api-docs.deepseek.com/api/create-chat-completion/) exige une instruction JSON dans le prompt et peut produire des espaces si le contenu ne correspond pas au format demandé.
- Les remises de cache, seuils de contexte, régions, tiers de service, outils et modalités peuvent modifier la dépense. Une réservation conservatrice ne dispense pas de rapprocher les usages reçus et les tentatives réellement envoyées.

Une tentative envoyée dont l'issue est inconnue reste `unknown`. Un reçu ultérieur connu ne la transforme pas en coût nul. Les [usages agrégés](https://docs.ollama.com/api/cloud-usage) et le [solde Ollama](https://docs.ollama.com/api/balance) ne permettent pas, à eux seuls, d'attribuer une dépense à une tentative en présence d'autres consommateurs du compte.

## Campagnes et portée de validation

Le contrôleur natif `campaign` utilise le même registre que les commandes
`providers`. Les quinze presets ci-dessus sont sélectionnables pour une campagne,
avec un identifiant de modèle exact, un endpoint et des options explicites. Le
[guide des campagnes](CAMPAIGNS.md) décrit le manifeste `nimfactory.campaign/0.1`,
les commandes `version`, `prepare`, `run`, `inspect` et les preuves conservées.

Le mode strict exige un catalogue frais pour chaque cible sans attestation
`local_only`, avec un prix connu pour l'identité exacte
`provider` + `model` + `base_url`. Le fichier est figé et son contenu fait partie
de l'identité de reprise. Le contrôleur ne rafraîchit pas les prix en cours de
campagne et ne crée aucun tarif de remplacement. Le `BudgetLedger` du moteur
reste l'unique autorité de réservation et de consommation.

Chaque configuration doit réussir tous ses scénarios `prequal` avant ses
scénarios `main`. Chaque `coder_mode` utilisé en phase principale doit être
couvert par une préqualification du même mode. Les reçus d'exécution du lot 1a,
les échanges HTTP capturés et l'oracle extérieur exécuté sur l'arbre accepté
participent à la qualification. Une configuration admise ou une réponse HTTP
réussie ne suffit pas à qualifier le modèle. Une issue inconnue arrête la
campagne et sa reprise ne déclenche aucun rejeu automatique.

Les tests de transport et de CLI utilisent exclusivement des serveurs de boucle
locale, des réponses synthétiques et des tarifs synthétiques réservés aux tests :
**zéro appel fournisseur payant**. Ils ne consomment pas l'enveloppe Ollama Cloud
et ne démontrent pas l'aptitude de tous les modèles aux missions du builder.
Une campagne réelle exige toujours un candidat identifié, un objectif et une
enveloppe autorisée. Les commandes de métadonnées de cette page ne la lancent pas.

[`scripts/m12_campaign.py`](../scripts/m12_campaign.py) reste un outil historique
de régression Ollama local + OpenAI. Il n'est pas étendu aux nouveaux presets ;
le point d'entrée général est `campaign`. Ses limites de catalogue et de gateway
ne constituent pas une procédure à reproduire dans le contrôleur natif.
