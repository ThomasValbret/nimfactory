# M12-R6, passe 1/2 — qualification honnête et Studio

Base 2d9332156d782d770a0688402b84166dfb0ed982. Reprise sélective du correctif Studio f978de8 et des ajustements Ollama publiés sur experimental a3f77fe, sans importer les traces. Le HTTP 400 du banc est une commande inconnue volontaire, non une preuve d'échec run.

- Garde nil dans statusStrip ; nouveau témoin Chromium d'un run déterministe via POST réel, receipt durable done, arbre accepté et zéro appel modèle après planification. Création et rechargement toujours exercés. Playwright obligatoire sur le shard Studio et R6 ; reconstruction du binaire en mode strict, marqueur exigé.
- Runner : statut explicite des oracles, routes, négatifs et relay ; pas de négatif PASS sans exécution ; preuve de passage codeur distincte du seul planificateur. Tests self-test hors réseau.
- URL Ollama loopback dédiée, contrôle du digest installé, effort none uniquement local.
- Limites : aucune qualification réelle lancée ; vérification Nim/Chromium et self-test attendus de la CI. Pas de changement SDK, pas de fusion, aucun appel facturé. Passe 2 : périmètres indépendants, interface typée plan/revise, diagnostic/réparation bornés, délai hôte compatible profils et tests de replay.
