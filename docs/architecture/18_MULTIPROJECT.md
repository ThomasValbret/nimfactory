# 18 · Serveur multiprojet

[Sommaire](README.md) · Isolation, équité, exploitation et sauvegardes

## Source d'autorité

Le serveur conserve les projets, historiques et livraisons. Le poste conserve ses préférences et brouillons. Une copie exportée n'est pas synchronisée automatiquement. Une réimportation crée une nouvelle base après estimation des écarts. Plusieurs fenêtres peuvent observer la même mission. Toute modification concurrente porte une précondition de version.

```text
data/
  control.sqlite
  projects/<projectId>/
    repo/
    runs/<runId>/attempts/<attemptId>/
    artifacts/<digest>/
    releases/<releaseId>/
    previews/<previewId>/
  toolchains/<profileDigest>/
```

Les noms visibles sont des attributs. Les chemins internes utilisent uniquement les identifiants opaques validés. Un renommage ne change aucune racine. Un projet importé est copié sur le serveur sans toucher au dépôt d'origine. Le moteur inventorie les fichiers suivis et les modifications locales autorisées, propose les exclusions de secrets et montre le manifeste avant transfert sensible.

## Partage et séparation

| Ressource | Partage permis | Frontière |
|---|---|---|
| Compilateurs et templates qualifiés | Lecture seule avec empreinte | Aucun script du projet ne peut les modifier |
| Cache d'objets produits | Limité au projet et au profil | Les sorties privées ne sont pas visibles entre projets |
| Modèles | Places et files communes | Contexte, politique de données et usage attribués à chaque mission |
| Mémoire conversationnelle | Même projet et droit | Jamais injectée depuis le dernier onglet actif |
| Bases et affichages d’essai | Aucun partage implicite | Instance, port et bus distincts par tentative |
| Contrôle | Service et base de contrôle communs | Toutes les lectures sont filtrées par acteur et projet |

### Admission et ordonnancement

Le superviseur sonde CPU disponibles, mémoire déléguée, stockage et capacités des fournisseurs. Valeurs initiales de laboratoire pour une machine à quatre cœurs ou plus : deux compilations, deux envois simultanés et un aperçu interactif par projet au maximum. Réserver au système au moins un cœur logique lorsque possible et un quart de la mémoire. Réduire les places si l'estimation des pics ne tient pas. Une limite par projet ne remplace pas la limite globale. Ces paramètres sont configurables.

Appliquer H06 de [Heuristiques calculables](14_HEURISTICS.md) entre projets puis H05 dans le projet. Si A remplit toutes les places, B obtient la première place libérée à service virtuel inférieur. Ne pas interrompre une écriture en cours uniquement pour rétablir l'équité. Lors d’une saturation de disque, suspendre les nouveaux travaux producteurs de fichiers, conserver l'accès aux journaux et réserver l’espace des opérations de clôture.

### Cycle de vie

- **Créer ou importer.** Allouer l'identité, inscrire le propriétaire, produire le premier instantané, puis autoriser les commandes. Une création interrompue est rapprochée par identifiant de commande.
- **Ouvrir.** Retourner résumé, version et curseur communs. Charger à la demande les arbres et traces volumineuses. Les événements d'un ancien onglet n'altèrent pas celui qui est affiché.
- **Archiver.** Interdire les nouvelles mutations, laisser finir ou suspendre les effets, conserver les reçus et les références d’artefacts.
- **Restaurer.** Vérifier les empreintes, réconcilier les actions ouvertes et ouvrir en lecture seule tant que la cohérence n'est pas établie.
- **Supprimer.** Commande distincte avec autorisation et liste des versions concernées. Aucun retrait d’un projet ne libère des réservations incertaines.

### Sauvegarde et observabilité

Utiliser l’[API de sauvegarde SQLite](https://www.sqlite.org/backup.html) pour un instantané cohérent. Conserver les objets immuables référencés durant toute la copie. Sauvegarder la liste des références Git et des paquets, puis tester une restauration dans un répertoire indépendant. Un objet manquant rend la version indisponible. Ne jamais copier uniquement le fichier principal d’une base WAL active.

Observer par projet les files, temps d'attente, saturation, âge du dernier battement, volume des artefacts, dépenses et effets en rapprochement. Journaliser les identifiants et diagnostics expurgés. Les traces de code et de prompt restent privées. Tester deux projets contenant un fichier et une table de même nom, avec un agent lent, un arrêt serveur et un changement d'onglet. Contrôler données, budgets, journaux et ordre de reprise.

---

[← Gestionnaire graphique](17_WORKFLOW_EDITOR.md) · [Sommaire](README.md) · [Contrats et persistance →](19_CONTRACTS_AND_STORAGE.md)
