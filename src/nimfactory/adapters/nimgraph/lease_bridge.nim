## Bridge: project/step leases stay on RunStore (nf_leases); DAG activations
## consume nimgraph LeaseStore (C2) via the executor adapter.
## See docs/decisions/2026-12-01-m7-leases-ownership.md.

import std/[options]
import core/[lease, types_ports]

export LeaseStore, newMemoryLeaseStore, DefaultLeaseTtlMs

proc defaultGraphLeaseStore*(): LeaseStore =
  ## Default in-process LeaseStore for DAG activations (nimgraph C2).
  newMemoryLeaseStore()

proc withGraphLease*(
    baseLeaseStore: Option[LeaseStore] = none(LeaseStore);
    ttlMs: int64 = DefaultLeaseTtlMs): tuple[store: Option[LeaseStore], ttlMs: int64] =
  ## Prefer an injected store; otherwise install the nimgraph memory store.
  let store =
    if baseLeaseStore.isSome: baseLeaseStore
    else: some(defaultGraphLeaseStore())
  let ttl = if ttlMs > 0: ttlMs else: DefaultLeaseTtlMs
  (store, ttl)
