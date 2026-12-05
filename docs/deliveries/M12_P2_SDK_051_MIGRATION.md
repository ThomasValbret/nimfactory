# M12 P2.1b — Migration SDK 0.5.1 (candidat)

## Identité

- Base Factory : `852a7911bbe67c8b9cdabdefcbe691c65c09f9f1` (PR #56 fusionnée ; CI 47481928490 verte).
- Ancien SDK : `2c8972af2daab88616e9e2a824a171e227248229`.
- Nouveau SDK : `7c8ce9233034fec7aa9743d30cd2a341a764c23a`, version 0.5.1, fusion SDK #147. Arbre 4cf87b076796b1ddbee6b57eea7e6ab94680a43c identique à la tête qualifiée ef0e9272bf1df17d0a2f976d2d8b95c18c191beb.
- [Qualification SDK](https://github.com/ThomasValbret/NimAgentLibrary/actions/runs/47481775412) : jobs test, acceptance SDK/work-context/memory-MCP/convergence-CLI/usage/profiles/installation et examples verts ; jobs conditionnels plateforme/push non exécutés dans ce run. PR #148/#149 non incluses dans ce pin. nimgraph inchangé.

## Migration et inventaire

| Frontière | API SDK 0.5.1 / traitement |
| --- | --- |
| AgentBuilderPort | AgentOptions / buildAgent, liste sélectionnée par mandat, confirmation hôte, pas de découverte ambiante de skills ou interface ; anciens outils admis avec requireExplicitPermissions=false jusqu'au lot de catalogue. |
| BrokerPort | AgentOptions / buildAgent en emDirect pour prompt simple ; génération native structurée inchangée. Aucun nouveau provider, aucun retry ajouté. |
| Work tools | newWorkTools/newProjectTools, newWorkEditor, permissions et révisions exactes conservés ; contrats SDK effectPrepare/effectProbe inspectés, tests M10B réexécutés par CI. |
| Messages et usage | Message/TokenUsage/finishReason/counterPresence, codecs historiques conservés. |
| Contexte et délégation | task_assembler, store_contract, selection, startDelegation présents ; le témoin spécialiste historique conserve son assemblage, pas de nouvelle capacité annoncée. |
| Journal / hooks / mémoire | Les exports journal, hooks, session et storage sont présents ; pas de reprise SDK durable introduite. |
| Interfaces | SDK 0.5.1 permet les modules optionnels ; pas de CLI/TUI SDK instancié par Factory. |

## Pins

SOURCE_REVISION devient l'unique source des valeurs par défaut de fetch et des six scripts Wave A/B et reprise. Les overrides explicites restent pour expérimentation locale ; la CI refuse toute divergence avec SOURCE_REVISION. Le checkout refuse un vendor sale avant changement de SHA, ne force pas l'écrasement, vérifie le SHA final. Aucun vendor modifié dans ce commit, aucun index public ajouté.

## Qualification

- bash scripts/test_vendor_pins.sh : valide SHA unique, absence, doublon, branche non SHA et suffixe malformé ; intégré à Wave A.
- tests/service/test_agent_builder_safety.nim : sélection de schéma au premier BrokerPort.invoke et agent sans outils ; tests existants de refus/accord, budget, coût inconnu et troncature maintenus.
- CI existante inchangée : F0 + Wave A, Wave B core/engine/studio, recent, E2E 1–4, pureté et agrégateur. Reproduction : bash scripts/fetch_sdk.sh ; nimble testf0 ; bash scripts/test_wave_a.sh ; bash scripts/test_wave_b_m1.sh ; jobs recent/E2E de .github/workflows/ci.yml.
- Pas de compilation Nim locale ni de fournisseur réel ; le repin est un candidat, aucune qualification Factory ni livraison binaire revendiquée avant CI verte.

## Suite

P2.1c : catalogue et constructeur universel, permissions explicites et capacités déclarées ; P2.1d reprise/effets/baux ; P2.1e mémoire et contexte. Ne pas dupliquer BudgetLedger, BrokerPort ou RunStore.
