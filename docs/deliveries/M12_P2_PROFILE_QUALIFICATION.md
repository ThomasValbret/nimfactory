# P2.1f.4a — Banc d'homologation hors ligne des profils

Base 685f6b17cd34c3a96030dc3c9c8318cc8d51bb91, CI main 47657610476 verte 11/11, SDK 7c8ce9233034fec7aa9743d30cd2a341a764c23a inchangé.

## Mandat et portée

La campagne vérifie huit compositions effectivement sélectionnées par les routes actuelles : direct/planner/reviser 1.1.0, coder.edit/create/verify 1.1.0, specialist.ro 1.0.0 (lecture) et 1.1.0 (recherche). Les six anciennes variantes de route et neuf profils planifiés restent hors qualification. Aucun profil n'est modifié et le moteur ne lit pas le rapport comme une autorisation. La qualification d'un profil est limitée à un périmètre de preuves et un tuple exact profil/contrat/catalogue/SHA Factory/arbre adaptateur/pins/options de compilation/binaire.

## Réception

- Directs : SDK réel, serveur HTTP loopback, clés synthétiques ; réponse valide transport (pas de garantie de plan correct), 429 exactement un POST, retry altéré zéro POST, reçu exact et usage. Contrat mission et contre-épreuves de troncature/outils/reçu absent rejoués dans test_role_routing.
- Codeurs : runner de production, vrai SDK, broker injecté avec réponses déterministes, dépôt Git temporaire, ledger existant ; search/read/edit réel avec révision, création puis lecture, commande approuvée avec stdout et refus d'identifiant non approuvé. Vérification des octets indépendamment du texte final, fichier protégé inchangé, création hors scope sans effet, version inconnue zéro appel, compteurs de dispatch/inférence et coût connu. Ce test n'est pas un verdict de livraison ; le corpus projet/E2E reste obligatoire.
- Spécialistes : route runSpecialistDiagnose réelle, lecture seule et recherche seule séparées, refus d'un outil d'écriture avant appel, observation effective du résultat de l'outil, fichiers préservés, identité/version exacte et compteurs.
- Reçu de test produit seulement après assertions ; le runner Python stdlib indépendant vérifie l'identité, les empreintes canoniques des profils et du catalogue, les observations, les sorties des suites et l'absence de doublons. Compile et exécute trois binaires. Rapport JSON et journaux uploadés en CI même si échec ; pas d'attestation si un témoin manque. Le shard profiles fait partie du required check offline-suites.

Reproduction : checkout propre, vendors épinglés installés comme en CI, Nim 2.4.2, puis `python3 scripts/qualify_agent_profiles.py`. Résultat `build/agent-profile-qualification/report.json`, logs de compilation et d'exécution. Empreinte du binaire effectivement exécuté et SHA des logs. Aucun appel fournisseur payant.

## Limites / suite

L'état positif est offline_witness_passed, non homologated. Le rapport laisse toutes les autres entrées non testées, en échec ou historiques ; ne promeut rien. Le contrôle indépendant de la revue P8, résultats métier formels, limites physiques exactes (tokens/contextes, temps, plafond tool calls aux frontières), robustesse aux crashes, effets arbitraires de commandes approuvées, compatibilité réelle de chaque provider et combinaisons de capacités optionnelles restent à traiter. Défaut identifié à la lecture : SpecialistDiagnoseRequest.maxToolCalls n'est pas encore traduit en limite d'instance séparée dans le runner natif ; ne pas homologuer ce plafond particulier. Les tests exercent un seul outil RO, pas ce plafond. Aucun certificat de sécurité de confinement ni preuve d'autonomie d'un LLM réel. P2.1f.4b traite les lacunes de qualification et revue ; P2.1f.5 introduira le verrou de compatibilité indépendant, sans se fier à un booléen dans un reçu.

Décision de séparer la première campagne de toute promotion et de ne pas modifier le runtime dans ce lot. Pas de compilation locale Nim disponible ; la CI doit réellement produire les preuves avant revendication. Pas de fusion.

Complément : le serveur loopback capture le corps synthétique de la requête ; les témoins directs vérifient le mode JSON réellement demandé sur le fil, le plafond de sortie de 4096, les messages et l'absence de tools. Le rapport lie aussi config.nims, le runner et l'identité CI ; il refuse de réutiliser un dossier d'artefacts existant. Pour relancer localement, archiver le dossier précédent avant reproduction.
