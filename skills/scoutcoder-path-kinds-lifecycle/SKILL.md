---
name: scoutcoder-path-kinds-lifecycle
description: Choose native authoring and verification operations appropriate to the capability; promote and wire only when packaging requires it. Use when creating or changing a workflow task, entity, property, Python task, test file or probe, or when choosing between path_validate, path_smoke, path_run, debug_task or planning a promotion. Entity/property/Python-task formats, naming rules and identifier TSVs belong to the scoutcoder-entity-authoring skill instead. Triggers path_write, path_validate, path_smoke, path_run, debug_task, promote, paired test, draft, test_file kind, probe kind, wire into workflow.rb, reload_workflow.
---

# Path-kind operational lifecycle: author, validate, test, probe, promote

## What this skill covers

HOW to run the loop for one artifact through ScoutCoder's six registered
path kinds: runner choice, optional promotion and
wiring. WHAT to author for entities, properties and Python tasks (formats,
naming rules, identifier TSVs, production-vs-dev dispatch) is owned by the
sibling skill `scoutcoder-entity-authoring`; this skill drops that detail.
Virtual-path rules, per-kind roots and validate check lists are owned by
[doc/user/PathKinds.md](../../doc/user/PathKinds.md).

## Use the smallest sufficient native lifecycle

See [Native authoring](../../doc/user/NativeAuthoring.md) for executable
examples. A working `share/` draft may be the complete deliverable; do not
promote simply because a path kind offers that operation. Author using the
canonical virtual path, validate its contract and choose a representative
native probe or assertion-based test. Smoke is a separate registration
check; it explicitly loads the source and does not establish consumer
availability. If consumer availability is required, reload in the actual
consumer runtime and invoke there, or report the handoff boundary.

## Choosing the check (decision table)

| Claim you need to support | Tool | Boundary |
|---|---|---|
| File is syntactically the right shape | `path_validate` | Static; runs nothing |
| Task job constructs / entity registers / property accessor resolves | `path_smoke` | Source kinds only; no task execution, no property dispatch |
| Behavior assertion holds | `path_run` (`kind: "test_file"`) on the paired test | Fresh process, UNSANDBOXED by design; trusted code only |
| Ad-hoc snippet against the loaded workflow | `path_run` (`kind: "probe"`) | Fresh unsandboxed child, caller's authority |
| Invoke the workflow task itself | `debug_task` | Follows target workflow export mode; inspect returned output |

Behavior claims need representative execution and assertions or inspection
of the actual result, never smoke alone. A named probe may suffice.

## Promotion doctrine

- Promotion moves one resource; it does NOT wire `workflow.rb`, load the
  promoted file, relocate the paired test, or coordinate multi-file
  changes. Related resources promote separately.
- Every promotion result reports the destination and a
  `promotion_status`: `succeeded` (the promoting process's immediate
  reload ran — not a fresh-process or consumer guarantee), `reload_failed`
  (move complete; only the reload failed — the result carries the original
  diagnostic; fix the cause and reload, do not re-promote), or `deferred`.
- Related promotions in sequence (the canonical case: an entity, then its
  properties) should DEFER the per-promotion reload: pass the caller
  argument `defer_reload: true` to each promote, then wire once and reload
  once —
  1. promote the entity with `defer_reload: true` (result:
     `promotion_status: "deferred"`; `deferred_reload` names the root to
     reload later);
  2. promote each property with `defer_reload: true`;
  3. wire `workflow.rb`: entity require BEFORE the LiveWorkflow share
     load, property require AFTER;
  4. force the reload in the consumer's tool runtime or the parent that
     will fork its jobs, then verify through the intended caller as above.
     Reload is root-scoped and process-local — it does not propagate to
     other runtimes.

For tool arguments, receipt fields and handling a separate consumer process,
see [the reload procedure](../../doc/user/PathKinds.md#force-the-reload-and-verify-consumer-access).

## Fresh process is not fresh result

Test runners start a new process, but Scout's job/Step caches outlive it.
For a regression check use a test-owned job identity or a representative
nonpersistent probe. Inspect cache status; only clean the exact persisted
job when replacement is authorized. Live exec exports need no clean.

## What the loop does NOT decide for you

Artifact formats, naming rules (entity CamelCase, property snake_case),
the extend-line ownership rule and identifier TSVs are
`scoutcoder-entity-authoring`'s territory — check that skill before
authoring; this skill only moves the artifact through the loop.

## Common mistakes

- Promoting and assuming the artifact is live (no `workflow.rb` wiring
  happened).
- Expecting the paired test to move with its source (it does not).
- Using `path_smoke` as evidence of behavior.
- Editing non-registered files (wiring, docs, data) with path tools — the
  kinds address ONLY their six roots; use Workspace for everything else.
- Treating engine authorization as a sandbox; `path_run` runs trusted
  code unsandboxed (both kinds).

## Going deeper

- Virtual paths, roots, validate lists, trust boundaries, lifecycle:
  [doc/user/PathKinds.md](../../doc/user/PathKinds.md).
- Runner choice, exit codes, running a task directly, documentation during
  promotion: [doc/user/Testing.md](../../doc/user/Testing.md).
- Tool-by-tool selection table:
  [doc/user/ToolSelection.md](../../doc/user/ToolSelection.md).
