# Authoring entities and Python tasks

Entity modules and their properties are authored as DRAFTS through the
`entity` and `entity_property` path kinds: `path_write kind=entity
path=<name>` writes `share/entities/<name>.rb` and `path_write
kind=entity_property path=<entity>/<property>` writes
`share/entity_properties/<entity>/<property>.rb`. Scout-gear's
`LiveWorkflow` loads entity drafts before property drafts on every
workflow reload.

Promotion moves drafts into `lib/<workflow>/entity/` (entity files) and
`lib/<workflow>/entity/<entity>/<property>.rb` (property files). Promoted
files are not loaded automatically: wire them into the owning workflow's
loader explicitly. Do not relocate drafts to the promoted tree expecting
the LiveWorkflow loader to discover them.

## Naming

Use the full Ruby constant name as one virtual path component. Each
component of the constant matches `[A-Z][A-Za-z0-9]*`, including acronyms
such as `TF`. Property names use snake_case (`[a-z][a-z0-9_]*`).

| Ruby module | Entity path | Property path |
|---|---|---|
| `TF` | `TF` | `TF/label` |
| `AGS::TF` | `AGS::TF` | `AGS::TF/label` |

For `AGS::TF`, the entity file is `share/entities/AGS::TF.rb`. Define the
namespace and entity together so the draft can load in a fresh Ruby
process:

```ruby
module AGS
  module TF
    extend Entity
  end
end
```

The property file `share/entity_properties/AGS::TF/label.rb` can then
reopen `module ::AGS::TF`. Ruby's compact declaration requires the parent
namespace to exist when the file loads; a leading `::` is Ruby source
syntax, not part of the virtual path, which starts with the first
namespace component.

Legacy snake_case entity names are still accepted by the validators, with
a warning; the acceptance rules and the constant-collision errors are
recorded in
[doc/developer/EntityHistory.md](../developer/EntityHistory.md).

## File shapes

The entity file declares the module named by its path and calls `extend
Entity` or `extend EntityWorkflow` inside that module. A property draft
reopens the same module and declares a property there; a typeless
`property :plain do` dispatches as `:both`. A complete entity file:

```ruby
# share/entities/DemoWidget.rb
module DemoWidget
  extend EntityWorkflow
  add_identifiers Path.setup(File.expand_path('../entity/DemoWidget.identifiers.tsv', __dir__))
  annotation :organism
end
```

The `add_identifiers` call is included only when an identifier TSV exists
beside the entity (see below).

A property draft is the property declaration plus body, wrapped in the
SAME entity module:

```ruby
# share/entity_properties/DemoWidget/label.rb
module DemoWidget
  property :label => :single do |prefix, suffix|
    "#{prefix}#{self}#{suffix}"
  end
end
```

An acronym entity stays all-caps, with the module name identical to the
file name:

```ruby
# share/entities/TF.rb
module TF
  extend Entity
end
```

A Python task draft carries the function definitions and an explicit
`scout.task(function)` registration, with its own top-level `import scout`
(after a module docstring and `__future__` imports when present):

```python
import scout

def greet(name: str = "World") -> str:
    return f"Hello, {name}!"

scout.task(greet)
```

## Identifier TSVs

Identifier TSVs live at `share/entity/<entity>.identifiers.tsv`. One must
be non-empty and have a header accepted by `TSV.parse_header` naming the
identifier formats it maps (for example, `#ID,Name`; identifier-file
conventions are documented once in scout-gear
`doc/user/WorkingWithEntities.md` § "Format and identifier translation").
The entity definition registers the file with `add_identifiers` at load
time; the path is constructed relative to the entity definition file, so
registration does not depend on the process's current working directory.
Identifier files are resource data, never loaded as Ruby, and a draft
should not overwrite an existing one casually.

## Exercising and verifying drafts

See [Native authoring](NativeAuthoring.md) for a complete single/list dispatch example. Semantics need not be installed or exposed for native development checks. Use `path_run` with `kind: "probe"` to exercise a draft in a fresh Ruby
process that loads the owning checkout. After promoting and wiring the
definitions, force a reload of that checkout in the runtime serving the
consumer — a reload performed only by a separate ScoutCoder process
updates its own registry. Follow [the reload
procedure](PathKinds.md#force-the-reload-and-verify-consumer-access) and
verify through the intended consumer (for example, for Research, that
Semantics lists the full entity type and `entity_property` returns the
expected value for a known identifier).

## Inspecting entities with list_entities

Use `list_entities` to inspect every entity module known to the process:

```ruby
entities = ScoutCoder.job(:list_entities).run
```

Use `entity_type: "AGS::TF"` for an exact loaded module, `prefix: "AGS"`
for a family, or `compact: true` for qualified names only. With no inputs the task returns one record per module that has extended
`Entity` in the current process, deduplicated through the append-only
`Entity::MODULES` registry (a workflow reload re-extends the same module
object, which would otherwise duplicate rows); framework modules appear
alongside the workflow's own entities. Its sorted results include each
entity's name, module, detected base kind, annotations, formats,
identifier files, registered properties, effective dispatch, persistence
flags, and inferred source candidates in the current checkout (not proof of loaded origin) (for example, `AGS::TF` and
`Other::TF` have separate source entries). Effective dispatch is inferred
from generated method names, so it cannot distinguish the original
`:single2array` alias from `:single`, or `:array2single` from `:array`.
The underlying helper also accepts an explicit module scope restricting
the listing to that module's own entity constants; the task itself
exposes no input for it.

The four property dispatch types (`:single`, `:array`, `:multiple`,
`:both`), their receiver and return shapes and their caching traps are
detailed in [doc/developer/PropertyDispatch.md](../developer/PropertyDispatch.md).
