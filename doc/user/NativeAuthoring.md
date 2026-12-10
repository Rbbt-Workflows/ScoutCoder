# Native authoring quick reference

ScoutCoder extends the **owning project workflow**. Ordinary scripts and
files belong to Workspace; a Scout task or entity property is useful when
there is a reusable computational or domain-object contract. A probe can
be the whole deliverable. No mandatory promotion sequence is implied.

## Choose the surface that matches the question

| Question | Native operation |
|---|---|
| What registered artifacts can I author? | `path_kinds`, `path_list` |
| What is the existing workflow task contract? | `list_tasks(compact: true)`, `task_inputs`, `task_code` |
| What entities are loaded here? | `list_entities(entity_type: "AGSTF")` (exact module), `prefix`, `compact` |
| How does a task, property or resource behave? | `path_run(kind: "probe", ...)` or `debug_task` for a task |
| Does the source have valid shape? | `path_validate` |
| Can the addressed source initialize/register? | `path_smoke` (explicit source load, not dispatch) |
| Do assertions hold through the owning workflow? | `path_run(kind: "test_file", ...)` |
| Is the new capability available to an ongoing consumer? | `reload_workflow` there, then actual discovery and dispatch |

A workflow inventory is not the current tool registry. An agent may have
native Scout capabilities without the separate Semantics workflow tools.
Do not infer that a workflow is missing from the machine because a tool is
not exposed to this agent. The direct authoring examples below do not
require Semantics. Read `help_get_repo_document(repo: "ScoutCoder",
document: "user/NativeAuthoring.md")` for this guide; use the other user
references for unfamiliar contracts, not an exhaustive source search.

## Addressing artifacts

| Kind | Virtual path (no physical prefix or suffix) | Default draft destination |
|---|---|---|
| task | `greet_user` | `share/tasks/greet_user.rb` |
| entity | `DemoWidget` or `AGS::TF` | `share/entities/DemoWidget.rb` |
| entity_property | `DemoWidget/label` | `share/entity_properties/DemoWidget/label.rb` |
| python_task | `greet_user` | `share/python_tasks/greet_user.py` |
| test_file | `entity_property/DemoWidget/label` | `share/test/entity_property/DemoWidget/DemoWidget.label.rb` |
| probe | `label_check` | `share/probes/label_check.rb` |

The path engine owns physical suffixes. Use `path_list` for canonical
virtual names. The physical `DemoWidget.label.rb` is **not** the virtual
property-test name. Do not copy its `DemoWidget.` prefix. If you have an
incorrectly named physical file, correct it with Workspace or the appropriate
path operation and validate the final destination. See [PathKinds](PathKinds.md).

## Example: native entity property

Adapt the module and property to the existing entity. For a minimal new
entity, write `kind=entity path=DemoWidget` with:

```ruby
module DemoWidget
  extend Entity
end
```

Write `kind=entity_property path=DemoWidget/label` with:

```ruby
module DemoWidget
  property :label => :single do
    "Widget #{self}"
  end
end
```

`path_validate` checks shape. `path_smoke` checks explicit source load and
registration. Neither dispatches a real identity. To check the actual
owning workflow's loading and native dispatch, make one trusted probe:

```json
{"kind":"probe","path":"label_check","source":"require 'json'\nwidget = Entity.prepare_entity('A', DemoWidget)\nraise 'wrong single result' unless widget.label == 'Widget A'\nlabels = Entity.prepare_entity(%w[A B], DemoWidget).label\nraise 'wrong list result' unless labels == ['Widget A', 'Widget B']\nputs JSON.generate(labels)\n"}
```

Call `path_run` with the above arguments. It preloads `workflow.rb` in the
owning checkout; do not manually require the draft within this probe if
claiming the owning workflow loads it. Ruby `Entity.prepare_entity` takes
the identity (or list) and the entity module. A `:single` property maps over
lists; `:array` receives a whole list and must return the appropriate shape
for single-receiver collapse. See [AuthoringEntities](AuthoringEntities.md)
and scout-gear's `doc/user/WorkingWithEntities.md`.

If a persistent assertion suite is useful, author `test_file` at
`entity_property/DemoWidget/label`, using `require 'test/unit'`, and run
`path_run(kind: "test_file", path: "entity_property/DemoWidget/label")`.
Use an actual representative identity, malformed identity, and expected
return shape appropriate to the scientific contract. For AGS, examples
include `Entity.prepare_entity('AHR', AGSTF).sign_profile` and
`Entity.prepare_entity(%w[AHR CEBPA], AGSTF).sign_profile`.

## Example: move a computation into a task

A small Ruby draft `kind=task path=greet_user` (replace `MyWorkflow` with the
owning workflow's actual constant):

```ruby
module MyWorkflow
  desc 'Return a greeting for the supplied name'
  input :name, :string, 'Name', 'World', nofile: true
  task :greet_user => :string do |name|
    "Hello #{name}"
  end
end
```

A Python draft `kind=python_task path=greet_user`:

```python
import scout

def greet_user(name: str = "World") -> str:
    """Return a greeting for the supplied name."""
    return f"Hello {name}"

scout.task(greet_user)
```

Ruby LiveWorkflow drafts load from `share/tasks`; Python drafts do not
register automatically through LiveWorkflow. For Python, validate the
registration, use the Python smoke check and the project's PythonWorkflow
loader, then execute through the actual registered task. See the
[Python task skill](../../skills/scoutcoder-python-task-authoring/SKILL.md).
For Ruby, a fresh native probe can call
`MyWorkflow.job(:greet_user, nil, name: 'Ada').run`. In a loaded owner runtime,
`debug_task(workflow: "MyWorkflow", task: "greet_user", inputs: '{"name":"Ada"}')`
exercises the addressed Scout job. Inspect result type and required inputs
with `task_inputs` when needed.

Do not pass `clean: true` casually: cleaning discards a persisted job result,
which may be shared scientific evidence. For a fresh computation prefer a
test-owned job or fixture; use the explicit clean or refresh policy only when
freshness is the point of the check, and retain the returned job identity
(`job_path`) so the result stays attributable and reproducible. A fresh
process does not automatically refresh persistent results. When the mechanics
themselves are under test, exercise fresh and cached behaviour separately —
a repeat call that reports `cache_replay: true` indicates a completed
result was already present, not proof of re-execution.

## Verification claims, not a required sequence

Choose the evidence that establishes the requested capability. A single representative execution may establish several claims; do not repeat checks solely because they appear in this table.

| Claim | Appropriate evidence |
|---|---|
| Definition has valid syntax and shape | `path_validate` |
| Source explicitly loads and registers | `path_smoke` (`verification_scope: explicit_source_load`) |
| Owner's normal loader includes the definition | Named `path_run` probe/test without explicitly requiring the draft |
| Representative behavior is correct | Probe with assertions or `path_run` test with nonempty passing assertions |
| Workflow task interface works | `debug_task` or ordinary task invocation; inspect the returned domain result |
| Intended consumer can use the capability | Representative invocation in that consumer's actual runtime |
| Persisted computation is fresh | Test-owned computation with evidence of actual execution, not just a fresh process |

`debug_task` respects the addressed workflow's export contract. For an
`export_exec` task it reports `execution_mode: live_exec`, invokes `Step#exec`,
returns no persisted `job_path`, and rejects `clean: true`. For other tasks
it reports `execution_mode: persisted_job`, uses `Step#run`, and retains the
job identity. `cache_replay` for persisted jobs records whether a completed
result was present before invocation (after accounting for requested clean);
it is not complete provenance under concurrent execution. Inspect `output`
as well as the outer `status` and `error`: the domain result may itself
report failure. Neither route unwraps the task's output.

## Execution and activation boundaries

- Workspace commands may execute under an OS sandbox. Native `path_run`
  and smoke checks execute trusted code in a fresh unsandboxed child under
  caller authority. They are intentionally different interfaces, not a means
  of evading authorization. Only agents authorized for native execution
  should receive these operations. The path engine controls path access;
  it is not an OS sandbox for Ruby code. A create-and-run probe requires
  write authorization in addition to the custom operation's read grant.
- `workflow_loaded` is the checkout identity in legacy receipts;
  `workflow_load_status` distinguishes `loading_workflow`, `workflow_loaded`,
  and `not_started`; `artifact_load_status` separately records attempted
  artifact loading and return. Python unittest does not preload the Ruby workflow.
  A loader failure before the probe body runs is not a property failure.
- `path_smoke` reports `verification_scope: explicit_source_load`, so
  successful smoke does not prove that the ordinary workflow loader includes
  the addressed file. Use a probe/test without explicit source requires for
  that claim.
- A LiveWorkflow draft can remain the final artifact when that is the
  project's established convention. Promote only for packaging or permanent
  organization. Promotion moves one source; wire the promoted source into
  the loader, entity before property. Use deferred reload for related moves.
- `reload_workflow(root: "current")` identifies the nearest ancestor of
  the current directory containing `workflow.rb`. It affects the serving
  process only. It
  does not rebuild already-prepared tool schemas or invalidate job caches.
  Reprepare tools if the exported task surface changed. An independent
  consumer must reload its own runtime and perform a representative call.
- A missing direct dispatch tool in your own roster does not preclude a
  consumer check: the underlying workflow can be invoked through the generic
  authorized task mechanisms. Inspect the real contract first with
  `task_inputs(workflow: "Semantics", task: "entity_property")` — its inputs
  are `entity_type`, `entity`, `property` (all required) and the optional
  `property_arguments` (a JSON object string) — then execute through the
  generic task route:

  ```
  debug_task(workflow: "Semantics", task: "entity_property",
             inputs: '{"entity_type":"AssociationItem","entity":"TP53~AHR","property":"part"}')
  ```

  Inspect the returned domain status and representative result to establish
  the task-interface claim. A persisted `job_path` identifies its evidence. Semantics also registers the batch task
  `entity_list_property` (`entity_type`, `property`, `entities` as an array,
  plus the same optional `property_arguments`), which returns a distinct
  envelope (`dispatch_mode`, `count`, `done`, `failed`, per-entity `records`).
  Both envelopes are the workflow's own contracts: a fresh native run returns
  symbol-keyed records, a cache replay re-reads the persisted JSON with
  string keys, and `debug_task` passes the raw `step.run` result through
  without unwrapping either shape.

  Entity-type resolution in `debug_task` dispatch uses the entity registry
  of the process serving the call, not only the addressed workflow. When
  ScoutCoder runs from the entity type's owning checkout, the owner's
  types are already loaded and the generic route dispatches them directly
  (the validated v3 case: `AGSTF` properties dispatched through
  `debug_task(workflow: "Semantics", task: "entity_property", ...)` from
  the AGS checkout). From a different checkout the owner may not be
  loaded, and dispatch fails with a bounded `unknown entity type` error
  that names the known types (running from this repository:
  `unknown entity type "AGSTF"; known: AssociationItem`). To dispatch such
  a type in a fresh runtime, preload the owning workflow in a compact native probe
  and run the verified contract directly. Save it as a named probe and run
  `path_run(kind: "probe", path: "semantics_dispatch_check")`:

  ```ruby
  # The probe runner preloads the owning checkout's workflow.rb (scout,
  # scout-ai), so locally registered entity types are already loaded.
  sem = Workflow.require_workflow 'Semantics'   # the consumer workflow
  step = sem.job(:entity_property, nil, entity_type: 'AssociationItem',
                                            entity: 'TP53~AHR',
                                            property: 'part')
  record = step.run
  status = record[:status] || record['status']
  raise "dispatch failed: #{record.inspect}" unless status == 'done'
  result = record[:result] || record['result']
  # The expected shape is this property's own contract, pinned by
  # test/ScoutCoder/tasks/test_generic_consumer_route.rb; do not copy it
  # onto other properties without checking them.
  raise "unexpected result: #{result.inspect}" unless result == [['TP53', '~', 'AHR']]
  ```

  For an entity type owned by another workflow, `Workflow.require_workflow`
  its owner before the consumer workflow inside the same probe. This
  sample is exercised through the named public probe in the integration fixture
  (`test/ScoutCoder/tasks/test_generic_consumer_route.rb`). The Step may
  replay a persisted result even in this fresh process.

  If Semantics is genuinely unavailable in the environment, report the
  consumer claim as unverified; native Ruby dispatch
  (`Entity.prepare_entity(id, Type).property`) still verifies the property
  itself, and that is not an equivalent Semantics-interface test.

## Handoff

Return the checkout, canonical artifact and physical destination, relevant
input/output contracts, checks actually performed, results or job paths,
loader/activation state and any outstanding consumer check. Use a concise
example invocation. Distinguish a source file from its registered capability,
a process-local registry from another agent's registry, and a fresh execution
from cached scientific computation. No prescribed number of probes or tests.
