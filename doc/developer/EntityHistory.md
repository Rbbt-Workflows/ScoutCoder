# Entity naming history and legacy acceptance

CamelCase (`[A-Z][A-Za-z0-9]*` components separated by `::`) is the
canonical entity naming convention; the acronym case (`TF`, kept all-caps
rather than flattened to `Tf`) is what motivated the switch. The `entity`
and `entity_property` validators
(`ScoutCoder::EntityDefinitionSupport.validate_entity_type_name!` in
`lib/ScoutCoder/tasks/entity_tools.rb`) still accept legacy snake_case
names (`[a-z][a-z0-9_]*`, e.g. `demo_widget`) so older drafts keep
validating:

- A legacy name validates with a warning and keeps the user's spelling in
  the virtual path (`share/entities/demo_widget.rb` stays
  `demo_widget`); nothing is renamed or hard-rejected.
- Its module constant is the Rule-B camelization —
  `demo_widget`.split('_').map(&:capitalize).join → `DemoWidget`. Rule B
  collapses underscore runs, so `a_b` and `a__b` both yield `AB`, and it
  mangles CamelCase input (`DemoWidget` → `Demowidget`), which is why
  canonical CamelCase names must pass through `constant_name` unchanged
  (and why `Misc.camel_case` is not used for this direction: it also
  splits digit runs and does not round-trip hex/digit-bearing names).
- Two sibling cases are HARD errors: a snake name whose Rule-B constant
  collides with the constant of a coexisting CamelCase draft
  (`demo_widget.rb` + `DemoWidget.rb` both → `DemoWidget`), and two
  snake names whose constants collide (`a_b` + `a__b` → `AB`).

The convention is ratified by the decision artifact
`var/cortex/artifacts/reports/entity-case-convention-decision.md`.
[Path kinds internals](PathKindsInternals.md) records the tier-mapping
ratification status that builds on this decision.
