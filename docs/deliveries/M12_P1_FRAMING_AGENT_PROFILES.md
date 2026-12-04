# M12 P1.1b — Cadrage facultatif et profils d'agents restrictifs

Base cf5d5392cea4126d066a4a5b6bd1d8ef7715305a (#51 fusionnée). Le plan peut proposer jusqu'à huit questions facultatives identifiées, chacune avec hypothèse explicite. Le plan actif est la source de vérité; compatibilité optional_question historique. Studio et reçus exposent les questions; les réponses utilisent la révision déjà existante. Pas de nouveau blocage ou appel LLM automatique.

Les tâches natives peuvent déclarer agent_profile (max_iterations, allow_shell). Le profil ne peut augmenter le plafond hôte ni accorder de nouvelles capacités. Les checks moteur restent inchangés. Le candidat journalise le profil réellement résolu avant premier effet (rôle, outils, périmètre, plafond, budget). Révision de profil invalide la preuve de tâche. Studio expose les profils. Contre-épreuves ajoutées au banc M11 prompts déjà dans CI.

Limites : pas de registre de skills, création récursive de sous-agents, choix de fournisseurs automatique, ni de questionnaire interactif dédié (réponses par révision). Pas de compilation locale ni de fournisseur réel; CI requise. Aucun changement de matrice CI.
