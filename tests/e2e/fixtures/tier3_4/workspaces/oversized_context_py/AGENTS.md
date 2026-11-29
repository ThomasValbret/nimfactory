# AGENTS.md — oversized_context_py

- Respect strict PrepOrder context budget.
- Never silently truncate required context fragments; surface explicit `blocked` if budget exceeded.
