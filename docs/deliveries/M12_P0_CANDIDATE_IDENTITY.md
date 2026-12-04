# M12 P0.2 — Identité et conservation des candidats

Base main : fbc5e8226cd20878d7814be40704c3c3a3f95309. Commit CI indépendant e700651554f8eb2bc8bc1c4c8496a75b74295281 inclus dans la même PR pour éviter deux cycles de qualification.

- Base privée par tentative, y compris snapshot Git détaché ; plus de suppression du répertoire d'une tentative précédente par PID.
- Collision ou identité Git divergente : refus sans supprimer le worktree ; noms déterministes avec suffixe d'empreinte pour éviter collisions de sanitization.
- Journalisation du candidat complet avant premier envoi broker/outil, sous bail et epoch existants. Sur échec de cette publication, aucun agent lancé. Récupération utilise base et candidat déjà enregistrés ; vieux reçus indéterminés sans identité refusés.
- Registre historique candidat et preuves distinct du tip accepté. Snapshot de preuve à adresse de contenu, réutilisation si hash exact, refus si snapshot divergent. Au plafond, ne transforme plus le candidat brut en accepté.
- Préparation : empreinte récursive de contenu plutôt que noms et tailles racine.
- Studio et inspection : projection du candidat brut si aucun tip accepté. Pas de nouveau verdict de preuve sur ce candidat.

Tests : étendre test_m10_lotb_tooled_coder.nim (déjà dans Wave B), vérifier l'identité journalisée à l'intérieur du premier envoi, collisions entre repos et noms, conservation d'un worktree sale et bases distinctes. Aucun test retiré. CI seule peut compiler Nim ; aucune API payante.

Limites : reprise session SDK reste fraîche ; arrêt kill -9 au milieu de l'effet non rejoué indépendamment ; bases détachées conservées, GC à spécifier. Le registre historique n'est pas un stockage WORM ; édition utilisateur versionnée et verrouillage des chemins restent dans P0.4. Base cumulative de livraison (delta contre base initiale, pas cwd au moment d'inspecter) et preuve destination restent à compléter P0.3. Pas de migration destructive des anciens reçus.
