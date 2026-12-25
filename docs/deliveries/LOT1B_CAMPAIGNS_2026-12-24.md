# Lot 1b — Campagnes universelles : reçu de livraison hors ligne

## Résultat et périmètre

Le contrôleur de campagne est écrit en Nim et passe par le service de commandes du builder. Il sélectionne les fournisseurs du registre commun, conserve les reçus lot 1a par invocation, partage une autorité budgétaire et un RunStore, puis exige un oracle extérieur et des preuves intactes avant qualification. Le mode strict exige un catalogue frais ou une attestation locale admissible, ainsi qu'un devis du broker couvrant l'enveloppe de sortie. Une issue inconnue arrête la campagne sans nouvel envoi.

La livraison comprend les commandes `campaign version`, `prepare`, `run` et `inspect`, un contrat pur fermé, un guide utilisateur et un job CI parallèle `offline-campaigns`. Aucun contrôle CI existant n'est retiré. Le runner Python M12 conserve son usage historique ; les nouvelles campagnes passent par le contrôleur natif sans seconde table tarifaire.

## Identité de la preuve

| Élément | Valeur |
| --- | --- |
| Source publiée | [`7b5713d201fc9d68478736f9c2f4ace424f96666`](https://github.com/ThomasValbret/nimfactory/commit/7b5713d201fc9d68478736f9c2f4ace424f96666) |
| Commit local effectivement compilé | `a056b97cb800074154aa1e6470b15e47e027cae3` |
| Arbre Git identique, local et publié | `3b9ee1bb42a1d0139f6edafcd2fddc199619df81` |
| Binaire CLI exécuté, SHA-256 | `c24b422b26c9e82ccd78b6d3a8b248152381ef70ae7431414671b89644ce426c` |
| Compilateur | Nim 2.4.2 |
| NimAgentLibrary | `7c8ce9233034fec7aa9743d30cd2a341a764c23a` |
| nimgraph | `ea802b771f04369fd9227ddc15984e25f15f5a81` |

La publication par l'API Git donne un identifiant de commit distinct du commit local. L'égalité exacte des arbres a été vérifiée par `git diff --exit-code`, sortie 0, après récupération du commit distant. Le binaire identifie honnêtement le commit local compilé ; les tests ne prétendent pas avoir exécuté un binaire portant le SHA distant. Les ajouts ultérieurs de ce reçu et des journaux ne modifient pas le code testé. Aucun pin ni aucune dépendance n'a changé.

## Exécution vérifiée

```bash
bash scripts/test_campaigns.sh
```

La commande est sortie avec **0**. [Le reçu machine](../qa/lot1b_campaigns_2026-12-24/receipt.json) conserve les empreintes des journaux et du binaire, les pins et l'identité de compilation. Son empreinte est calculée sur le JSON UTF-8 compact à clés triées, sans le champ `fingerprint_sha256`.

| Groupe | Témoins réussis |
| --- | ---: |
| Contrat pur et sélection des 15 presets | 20 |
| Budget partagé et conservation de l'enveloppe | 4 |
| Admission du broker, options, devis et inconnus | 19 |
| RunStore, inspection et exclusion entre processus | 9 |
| Redirection de chemins refusée avant écriture | 2 |
| Suppression ou rollback du ledger refusés | 2 |
| Parcours réel du moteur, préqualification et reprise | 12 |
| Identité Git évaluée depuis le répertoire du module | 7 |
| CLI sur quatre protocoles et compteurs explicitement nuls | 5 |
| **Total** | **80** |

Les cinq témoins CLI exécutent les protocoles OpenAI-compatible, Anthropic, Gemini et Ollama Cloud, puis le cas d'usage nul. Chacun impose la même mission, deux cas réellement vérifiés par un oracle externe, exactement quatre POST sur une adresse de boucle locale, des reçus d'usage et de prix rapprochés avec le ledger, puis aucun nouvel envoi lors de la reprise ou de l'inspection. Le zéro de préparation n'est pas recopié comme compteur d'une exécution qui a envoyé des requêtes.

Les contre-épreuves couvrent aussi : préqualification échouée d'une autre cible, plafond partagé de trois envois, clés absentes, prix inconnus, dérive d'options, devis absent ou hors domaine tarifaire, oracle en échec, preuve précédente altérée par un cas ultérieur, trace modifiée, FIFO, liens symboliques, état `started` repris en `unknown`, suppression du ledger et restauration d'un ancien checkpoint. Des défauts ont été observés rouges pendant la revue, puis leurs témoins sont devenus verts sans retirer les assertions historiques.

Les régressions existantes F14, M11 étape 4, les quatre suites de qualification des profils, les huit témoins de profils, les neuf contre-épreuves du verrou et `test_profile_lock_v1` ont également été exécutés avec succès sur le commit intermédiaire `46bdaa7b3ebc030e9680c72b4db0b5f4f19e126d`. La CI de la PR doit requalifier l'ensemble des suites sur sa propre tête ; ce reçu local ne remplace pas son résultat.

## Limites et prochaine décision

- **Aucune inférence distante ou payante : dépense fournisseur 0 EUR.** Les prix et réponses de test sont synthétiques. L'enveloppe de 10 EUR Ollama Cloud reste disponible dans son périmètre autorisé.
- Les fournisseurs sont sélectionnables ; seuls les couples et missions effectivement exécutés pourront être qualifiés en réel. Les témoins CLI par protocole utilisent `json_patch` ; le mode `tooled` doit avoir sa propre préqualification. Les fixtures minimales ne démontrent pas l'autonomie généraliste.
- Le contrôleur est sérialisé et utilise un verrou POSIX. Le lot n'établit pas une qualification Windows ou une concurrence entre agents.
- Le verdict de campagne concerne l'arbre candidat accepté et recontrôlé. La livraison dans une destination, les interruptions de livraison et la cohérence de Studio restent des chantiers distincts.
- Une estimation issue du catalogue n'est pas une facture ni la garantie d'un plafond dur au niveau d'un compte fournisseur.
- Les seeds couvrent les fichiers réguliers, y compris cachés et leur caractère exécutable, avec exclusion explicite de `.git`. Les liens et fichiers spéciaux sont refusés ; les dépendances externes d'un oracle ne sont pas empaquetées automatiquement.

Le guide opérationnel et le manifeste complet sont dans [CAMPAIGNS.md](../CAMPAIGNS.md). Aucun lot suivant ni campagne payante n'est lancé par cette livraison.
