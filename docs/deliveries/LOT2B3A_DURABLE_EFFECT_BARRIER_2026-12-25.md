# Lot 2b.3a — Barrières durables contre la répétition des effets inconnus

Base : `20f6e7393cea9abe6cf53be0e8659544658b4e01` (fusion #94). Le contrat de réception sur la destination reste inchangé.

## Périmètre

- Les deux chemins d'orchestration de resume (commande publique et worker) n'enchaînent plus sur un retry_step ou un effet fournisseur inconnu. Le run automatique et la révision automatique refusent une tentative incertaine native ou legacy ; la reprise explicite project step déjà prévue reste une décision de l'opérateur. Aucun changement de comptabilité ni remise à zéro du coût inconnu.
- Les livraisons automatiques (run et décision d'étape) et les commandes publiques de livraison/rollback enregistrent un journal delivery_effect dans le RunStore avant init/checkout et écritures. Il conserve la destination, le préimage de contenu, l'état Git, le delta, l'identité de la tentative et la référence du backup. Les checkpoints précèdent l'application, les contrôles, le staging et le commit ; la fin est liée à la sauvegarde du reçu final. Les erreurs ne permettent une compensation terminale que si l'empreinte complète et l'état Git pré-delta observés sont restaurés.
- Un journal non terminal impose une réconciliation : affichage de l'intention et de l'état actuel, blocage des nouvelles écritures et appels modèles sur les chemins projet couverts. La transaction RunStore refuse l'effacement du journal pending ou sa modification par une autre tentative. Une observation de préimage ne constitue pas un acquittement.
- Les tests ajoutent la reproduction du cas legacy aux régressions existantes et un témoin de reprise d'un journal réellement persisté puis d'une écriture partielle simulée. La suite existante M11 vérifie déjà les livraisons/rollbacks. Le témoin ne tue pas un processus pendant Git commit.

## Limites / prochaine tranche

Cette tranche 2b.3a livre les barrières et l'inspection, pas encore l'opération explicite de résolution d'un commit déjà effectué, d'un rollback partiel ou d'un préimage restauré. Ne jamais effacer manuellement un journal pour reprendre. Les anciennes commandes graphe LocalExecutor, le verrou global interprocessus sur plusieurs projets, le confinement des effets hors delta et la convergence des politiques de copie restent distincts. Les snapshots sont des empreintes de contenu, non des transactions filesystem atomiques. Le journal est durable selon les garanties SQLite existantes, pas une preuve fsync de tout le préimage.

Aucun appel modèle ni changement de pin. Nim absent localement ; la compilation et les tests Nim sont à qualifier par GitHub Actions, aucun résultat de ces nouveaux témoins n'est revendiqué avant CI.
