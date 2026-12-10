# Capability contracts

These are semantic boundaries of the existing interfaces, not new classes,
path kinds, mandatory phases or a new handoff schema.

- **Capability:** reusable computational or domain interface in its owning
  workflow. A task/property definition is not a prepared agent tool.
- **Artifact:** source, test or probe addressed by the registered canonical
  virtual path and location. The Path Engine owns mapping and grants;
  ScoutCoder owns its kind-specific grammar and execution.
- **Runtime:** checkout, ordinary loader, loaded registry and prepared tools.
  Shared source does not imply shared process state. Reload affects the
  serving runtime only; it neither refreshes persisted jobs nor rebuilds
  another agent's tools. A consumer owns its own activation.
- **Evidence:** observed registration, execution, assertions, domain results,
  and job identity. A successful smoke is not behavioral evidence. A fresh
  child is not a fresh persisted computation. Match the check to the claim.
- **Handoff:** owner, canonical artifact and invocation, evidence of the
  requested behavior, and outstanding consumer action or limitations. The
  requester owns scientific intent and acceptance; ScoutCoder owns the
  implementation and its verification. Do not mandate a new serialization.

## Live versus persisted execution

Inspection of the current runtime and runtime actions are live operations.
Use `export_exec` and native `Step#exec` for such operations. Do not confuse
an explicit `Step#run` on a live-exported task with the agent export route.
`debug_task` follows the target workflow's existing export declaration
(the same distinction as `LLM.call_workflow`). Persisted computations retain
ordinary Scout job semantics, identity and provenance; do not invalidate
scientific results as an incidental effect of source loading. `clean` is
not a live-operation option. The pre-run cache flag is not concurrency-safe
proof of computation. Generic task inspection and invocation do not require
adding the consumer's tool roster to ScoutCoder.

## Runner boundaries

Native execution is trusted, not OS-sandboxed. Stage markers distinguish
workflow initialization from entering and returning from artifact loading.
An artifact may contain at-exit tests; returning from its load alone is not
a passing test. Suite discovery is limited to the selected registration's
roots and authorized files. Do not recover missing roots by broadening the
search. Receipts retain stage, exit and result information independently.

Consult [NativeAuthoring](../user/NativeAuthoring.md) for user-facing examples.
