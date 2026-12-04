# M12 P0.3 — Clôture et livraison vérifiée

Base main a914764bd4f4752c4d8cf9bd55245e82db02e684, PR #48 verte et fusionnée (CI 532 s). Aucun changement de matrice CI.

- max_steps/max_workflow_steps gouvernent uniquement le workflow ; max_agent_iterations indépendant, défaut 12, plafonné à 16 comme auparavant. Plus de compteur d'inférences inventé à partir du nombre d'outils.
- Politique automatique capturée avant première étape ; base de contenu conservée hors cwd. Livraison compare le candidat à cette base (ou au candidat précédemment livré) et refuse les conflits de préimage. Projets déjà exécutés sans base : livraison automatique en attente, inspection manuelle explicite possible. Refus d'un Git initial sale pour auto. Base temporaire durable par référence, pas de GC automatique.
- Oracle strict : code 0 et sortie PASS exacte. Exécuter le contrôle déclaré sur la destination réelle avant commit, contrôler empreintes et compenser le delta si échec. Reçu de destination distinct du candidat. Une modification ultérieure invalide la projection.
- États delivery_pending (non succès) et delivery_uncertain (si persistance échoue), delivered_local seulement sur reçu valide. Décision typée sous projectRun ne livre plus deux fois. Alias delivered_tree historique conservé pour build_and_verify et explicitement marqué candidate_legacy_alias.
- CLI : paramètres de politique, oracle, preview et plafonds exposés. Studio lit la même projection.
- Tests existants conservés, contre-épreuves oracle négatif sur destination, conflit avant inspection, dérive et idempotence, plafonds indépendants, synth.py par le CLI public avec fournisseur scripté hors ligne et oracle indépendant dans cwd.

Limites : compilation Nim et qualification exclusivement CI ; pas de fournisseur réel. Contrôle de destination exécute la commande/oracle autorisé par le demandeur, pas de nouveau sandbox/timeout dans ce lot ; une commande qui modifie des fichiers hors delta ne peut pas être compensée intégralement. Transaction FS/Git/SQLite après kill -9 reste à qualifier. Base de livraison conservée dans espace temporaire de l'hôte ; si disparue le moteur refuse. Les plafonds de modèle/outils supplémentaires restent gérés par le ledger/SDK, pas de nouveau plafond distinct dans ce lot.
