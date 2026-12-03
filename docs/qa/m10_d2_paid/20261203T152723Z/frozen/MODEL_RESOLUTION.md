# Résolution modèle « terra reflexion medium »

Demande utilisateur: terra reflexion medium

Slug API documenté OpenAI: `gpt-6.1-terra`

Effort raisonnement: `medium` (défaut OpenAI pour Terra; « reflexion » = reasoning)

Préflight: `/v1/models` contient `gpt-6.1-terra` (http 200); probe chat `reasoning_effort=medium` → http 200 content PONG

Binding campagne: `NIMFACTORY_PROVIDER=openai` `NIMFACTORY_MODEL=gpt-6.1-terra`

Note: le CLI factory n'expose pas d'env `NIMFACTORY_REASONING_EFFORT`; effort medium = défaut modèle (pas d'inject).
