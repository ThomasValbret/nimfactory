# Lot 2b.2 — vérifier la mission sur la destination réelle

Base : `18862f02026345815dbe9f6a30ec3bb682bd9aef` (fusion #93, CI de la PR réussie). Le lot 2b.1 sécurise l'identité autour des contrôles. Le présent lot réutilise le vérificateur de clôture sur le dossier effectivement matérialisé, y compris les fichiers utilisateur conservés hors delta.

## Changements

- L'inspection fixe le projet, la version de plan, la révision des exigences, les identifiants des obligations, l'empreinte du brief et celle de recipe.json. Si cette politique change, une nouvelle inspection est nécessaire.
- La livraison planifiée rejoue l'aperçu déclaré et exécute ensuite runFinalChecksOnFrozen sur la destination, avec sa propre empreinte, le runner et le magasin d'artefacts du moteur. Elle ne réemploie pas le ledger du candidat. L'échec précède le commit et déclenche la compensation du delta existante. La recette ne doit pas changer durant la livraison.
- Le reçu de destination porte le verdict et le ledger des obligations, liés à la destination réelle et à la politique inspectée. La projection exige leur cohérence et une empreinte actuelle. Une révision ultérieure du plan rend ce verdict périmé.
- Le parcours manuel sans contrat garde l'inspection, l'aperçu, la livraison et le rollback mais annonce delivered_preview_only et destination_preview_verified, jamais destination_verified. Les reçus historiques restent intacts ; leur lecture courante ne promeut plus un ancien aperçu en preuve de mission.
- La livraison automatique refuse une liste d'obligations vide. En l'absence de preview explicite, elle vérifie le candidat au moyen des obligations finales, conserve un reçu de mission candidat, puis vérifie la destination. Elle ne fabrique pas un PASS d'aperçu ; la réception automatique ne requiert plus une commande supplémentaire de l'utilisateur.

## Qualification demandée

Tests ajoutés dans les suites M11 étape 2, M10 Studio et E2E tier 1 existantes. Un candidat satisfait une obligation de sortie ; un fichier propriétaire hors delta fait échouer cette obligation sur la destination malgré PASS de l'aperçu. Vérifier la compensation, l'absence de commit, la préservation du fichier propriétaire, la reprise explicite réussie, les preuves sur la destination et l'invalidation après révision. Tester aussi la livraison autonome sans preview (candidat faux puis correct), le refus automatique sans obligations, la livraison manuelle preview-only et le rejeu d'un ancien reçu preview-only. Les fixtures simulant un projet clos déclarent maintenant leurs obligations. Le témoin Studio change explicitement de sémantique, sans supprimer les vérifications de matérialisation et rollback. Aucun contrôle CI retiré.

Compilation locale indisponible : les nouveaux témoins et les régressions doivent être exécutés en CI. Aucun appel de modèle, aucun changement de pin.

## Limites

Les vérifications portent sur le contrat actif admis, pas sur l'exhaustivité sémantique de la demande naturelle. La compatibilité des reçus legacy du vérificateur commun reste à traiter ; les reçus de destination ne constituent pas une nouvelle autorité RunStore. La vérification pré-commit est contrôlée par une comparaison post-commit ; un écart après commit interdit le verdict vérifié et nécessite réconciliation. La protection des effets inconnus, la persistance avant effet de livraison et la compensation de mutations hors delta relèvent du lot 2b.3. Les commandes de preview historiques restent optionnellement disponibles ; leur exécuteur distinct et la précondition d'index propre restent en place. Le rejeu depuis le store distingue la preuve historique et les obligations actuellement actives.