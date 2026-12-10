require File.expand_path('../../test_helper.rb', __dir__)
require 'json'
require 'securerandom'
require 'tmpdir'

# Consolidation-bout gap coverage: the generic consumer-verification
# route. ScoutCoder's authoring roster exposes no direct Semantics
# dispatch tool; when a consumer check is needed for a property owned by
# another workflow, the underlying workflow task can still be inspected
# and invoked through the generic task mechanisms (task_inputs for the
# contract, debug_task for execution). This pins that route against the
# installed Semantics workflow WITHOUT adding any Semantics tool to the
# ScoutCoder roster and without a mandatory Semantics dependency: every
# Semantics-touching test omits cleanly when Semantics is not installed
# locally.
class TestGenericConsumerRoute < Test::Unit::TestCase
  def semantics_available?
    # An installed but broken workflow is a test error, not an omission.
    return true if Workflow.workflows.any? { |workflow| workflow.to_s == 'Semantics' }
    file = Workflow.locate_workflow_file('Semantics')
    return false unless Open.exists?(file) && !Open.directory?(file)
    Misc.with_env('SCOUT_WORKFLOW_AUTOINSTALL', 'false') do
      Workflow.require_workflow('Semantics')
      true
    end
  end

  # A fresh native run returns symbol-keyed records while a cache replay
  # re-reads the persisted JSON with string keys; the route must work
  # with both (documented in doc/user/NativeAuthoring.md).
  def fetch(record, key)
    record[key] || record[key.to_s]
  end

  def test_authoring_roster_has_no_direct_semantics_dispatch
    # The route must not silently rely on ScoutCoder re-exporting the
    # consumer's tasks; only the generic task tools exist.
    assert_not_include ScoutCoder.tasks.keys, :entity_property
    assert_not_include ScoutCoder.tasks.keys, :entity_list_property
  end

  def test_task_inputs_inspects_the_consumer_contract_first
    omit_unless semantics_available?, 'Semantics is not installed locally'
    contract = ScoutCoder.job(:task_inputs, nil, 'workflow' => 'Semantics',
                                                'task' => 'entity_property').exec
    # The native ScoutCoder.job(...).exec surface returns the task_inputs
    # result with SYMBOL keys (a cache replay through this same surface
    # re-reads persisted JSON with string keys; the fetch helper elsewhere
    # in this file normalizes both).
    names = contract[:direct_inputs].map { |i| (i[:name] || i['name']) }
    assert_include names, 'entity_type'
    assert_include names, 'entity'
    assert_include names, 'property'
  end

  def test_debug_task_executes_the_consumer_task_through_generic_route
    omit_unless semantics_available?, 'Semantics is not installed locally'
    inputs = JSON.generate('entity_type' => 'AssociationItem',
                           'entity' => 'TP53~AHR', 'property' => 'part')
    receipt = ScoutCoder.job(:debug_task, nil, 'workflow' => 'Semantics',
                             'task' => 'entity_property', 'inputs' => inputs).exec
    assert_equal 'done', receipt[:status]
    assert_nil receipt[:error]
    assert_not_nil receipt[:job_path]
    assert_include [true, false], receipt[:cache_replay]
    output = receipt[:output]
    assert_equal 'done', fetch(output, :status)
    assert_equal 'AssociationItem', fetch(output, :entity_type)
    assert_equal 'TP53~AHR', fetch(output, :entity)
    assert_equal 'part', fetch(output, :property)
    assert_equal [%w[TP53 ~ AHR]], fetch(output, :result)
  end

  def test_debug_task_batch_route_has_distinct_envelope
    omit_unless semantics_available?, 'Semantics is not installed locally'
    inputs = JSON.generate('entity_type' => 'AssociationItem',
                           'entities' => ['TP53~AHR', 'AHR~TP53'],
                           'property' => 'part')
    receipt = ScoutCoder.job(:debug_task, nil, 'workflow' => 'Semantics',
                             'task' => 'entity_list_property', 'inputs' => inputs).exec
    assert_equal 'done', receipt[:status]
    output = receipt[:output]
    assert_equal 'done', fetch(output, :status)
    assert_equal 'list', fetch(output, :dispatch_mode)
    assert_equal 2, fetch(output, :count)
    assert_equal 0, fetch(output, :failed)
    records = fetch(output, :records)
    assert_equal 'TP53~AHR', fetch(records.first, :entity)
    assert_equal %w[TP53 ~ AHR], fetch(records.first, :result)
    assert_equal 'AHR~TP53', fetch(records.last, :entity)
    assert_equal %w[AHR ~ TP53], fetch(records.last, :result)
  end

  def test_debug_task_unknown_entity_type_is_a_clean_bounded_error
    omit_unless semantics_available?, 'Semantics is not installed locally'
    inputs = JSON.generate('entity_type' => 'NoSuchTypeAnywhere',
                           'entity' => 'X', 'property' => 'part')
    receipt = ScoutCoder.job(:debug_task, nil, 'workflow' => 'Semantics',
                             'task' => 'entity_property', 'inputs' => inputs).exec
    assert_equal 'error', receipt[:status]
    assert_equal 'ParameterException', receipt[:error][:class]
    assert_include receipt[:error][:message], 'NoSuchTypeAnywhere'
    assert receipt[:error][:message].bytesize < 300,
           'unknown-entity diagnostic must stay bounded'
  end

  # The doc sample (doc/user/NativeAuthoring.md, "Execution and activation
  # boundaries"): a compact native probe that requires the consumer
  # workflow and dispatches through its Step API directly. Mirrors the
  # documented sample verbatim so the guide cannot drift from an
  # executable contract, and pins that the route tolerates BOTH the fresh
  # symbol-keyed record and the string-keyed cache replay.
  def test_native_probe_route_runs_the_documented_sample
    omit_unless semantics_available?, 'Semantics is not installed locally'
    source = <<~'RUBY'
      sem = Workflow.require_workflow 'Semantics'
      step = sem.job(:entity_property, nil, entity_type: 'AssociationItem',
                                              entity: 'TP53~AHR', property: 'part')
      record = step.run
      status = record[:status] || record['status']
      raise "dispatch failed: #{record.inspect}" unless status == 'done'
      result = record[:result] || record['result']
      raise "unexpected result" unless result == [['TP53', '~', 'AHR']]
      puts 'consumer assertion passed'
    RUBY
    root = File.expand_path('../../..', __dir__)
    Dir.mktmpdir('scoutcoder-consumer-probe') do |dir|
      Dir.chdir(dir) do
        agent = LLM::Agent.new
        definition = ScoutCoder::PATH_KIND_PROBE_DEFINITION.dup
        definition['roots'] = {'tmp' => Path.setup(File.join(dir, 'probes'))}
        definition['project_root'] = root
        agent.register_path_kind('probe', definition)
        raw = agent.other_options[:tools]['path_run'].first.call('path_run',
          {'kind' => 'probe', 'path' => 'semantics_dispatch_check', 'source' => source})
        receipt = raw.is_a?(Hash) ? raw : JSON.parse(raw)
        assert_equal true, receipt['executed'], receipt.inspect
        assert_equal 'completed', receipt['execution']['exit_class'], receipt.inspect
        assert_match(/consumer assertion passed/, receipt['execution']['stdout'])
      end
    end
  end

  # Real dispatch vs cache distinction. A repeat call reporting
  # cache_replay: true proves reuse of the persisted result, not
  # re-execution; a first call on a fresh identity must actually execute.
  # Uses a per-run identity instead of clean: true so no shared
  # scientific evidence is ever discarded (the evidence-lifecycle
  # guidance in doc/user/NativeAuthoring.md).
  def test_debug_task_distinguishes_fresh_execution_from_cache_replay
    omit_unless semantics_available?, 'Semantics is not installed locally'
    identity = "TP53~AR#{SecureRandom.hex(10)}"
    inputs = JSON.generate('entity_type' => 'AssociationItem',
                           'entity' => identity, 'property' => 'part')
    run_once = lambda do
      ScoutCoder.job(:debug_task, nil, 'workflow' => 'Semantics',
                     'task' => 'entity_property', 'inputs' => inputs).exec
    end
    first = run_once.call
    assert_equal 'done', first[:status]
    assert_equal false, first[:cache_replay], 'a new identity must actually execute'
    second = run_once.call
    assert_equal 'done', second[:status]
    assert_equal true, second[:cache_replay], 'a repeat call must report cache replay'
    assert_equal first[:job_path], second[:job_path]
    assert_equal fetch(first[:output], :result), fetch(second[:output], :result)
  end
end
