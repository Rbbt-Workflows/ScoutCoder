require File.expand_path(__FILE__).sub(%r(/test/.*), '/test/test_helper.rb')
require 'json'
require 'open3'
require 'rbconfig'

class WorkflowToolsTest < Test::Unit::TestCase
  FIXTURE = 'C03Fixture'
  ROOT = File.expand_path('../../..', __dir__)
  GENERATED_TASK_COUNT = 60

  def run_task(name, params)
    ScoutCoder.job(name, nil, params).exec
  end

  # Dispatch a tool call through the real agent-facing surface
  # (LLM.process_calls over LLM.workflow_tools) and return the parsed
  # function_call_output payload of the ScoutCoder task result.
  def dispatch_tool(task_name, arguments)
    tools = LLM.workflow_tools(ScoutCoder, [task_name])
    assert_include tools.keys.map(&:to_s), task_name.to_s
    messages = LLM.process_calls(tools, [{ 'id' => "call_#{task_name}",
                                           'function' => { 'name' => task_name.to_s,
                                                           'arguments' => arguments } }])
    output = Array(messages).find { |m| (m[:role] || m['role']).to_s == 'function_call_output' }
    assert_not_nil output, 'dispatch must produce a function_call_output message'
    content = output[:content] || output['content']
    payload = begin
      JSON.parse(content.to_s)
    rescue JSON::ParserError
      flunk "function_call_output content is not JSON: #{content.to_s[0, 200]}"
    end
    payload = JSON.parse(payload['content']) if payload.is_a?(Hash) && payload['content'].is_a?(String)
    assert_instance_of Hash, payload
    payload
  end

  # ------------------------------------------------------------- C-03 ----

  def test_full_detail_listing_default_shape_unchanged
    entries = run_task(:list_tasks, workflow: FIXTURE)
    assert_instance_of Array, entries
    expected_count = GENERATED_TASK_COUNT + 3
    assert_equal expected_count, entries.length
    assert_equal entries.length, entries.map { |e| e[:name] }.uniq.length
    entries.each do |entry|
      { name: String, description: String, type: String, inputs: Array,
        source: Hash, dependencies: Hash }.each do |key, klass|
        assert entry.key?(key), "entry #{entry[:name].inspect} must have #{key.inspect}"
        assert_instance_of klass, entry[key], "#{entry[:name].inspect} #{key.inspect}"
      end
      assert_instance_of Array, entry[:dependencies][:static_declarations]
      entry[:inputs].each do |input|
        assert input.key?(:name)
        assert input.key?(:type)
        assert input.key?(:description)
        assert input.key?(:default)
      end
    end
    pick_color = entries.find { |e| e[:name] == 'pick_color' }
    assert_not_nil pick_color
    color = pick_color[:inputs].find { |i| i[:name] == 'color' }
    assert_not_nil color, 'color input must be reported'
    assert_equal 'select', color[:type]
    assert_equal 'red', color[:default]
    assert_equal true, color[:required]
    assert_equal %w[red green blue], color[:select_options]
  end

  def test_full_detail_listing_is_byte_compatible_without_new_options
    default_listing = run_task(:list_tasks, workflow: FIXTURE)
    explicit_full = run_task(:list_tasks, workflow: FIXTURE, compact: false, task_prefix: nil)
    assert_equal default_listing, explicit_full,
                 'passing compact: false / task_prefix: nil must not change the default output'
  end

  def test_compact_listing_is_names_only
    full = run_task(:list_tasks, workflow: FIXTURE)
    compact = run_task(:list_tasks, workflow: FIXTURE, compact: true)
    assert_instance_of Array, compact
    assert compact.all? { |entry| entry.is_a?(String) }, 'compact mode must return plain task names'
    assert_equal full.map { |e| e[:name] }, compact
    assert compact.include?('pick_color')
    assert compact.include?('report_status')
    assert compact.include?("generated_step_#{GENERATED_TASK_COUNT - 1}")
  end

  def test_task_prefix_filter
    all_names = run_task(:list_tasks, workflow: FIXTURE, compact: true)
    filtered = run_task(:list_tasks, workflow: FIXTURE, compact: true, task_prefix: 'generated_step_5')
    assert_equal all_names.select { |n| n.start_with?('generated_step_5') }, filtered
    assert_equal 10, filtered.length

    pick = run_task(:list_tasks, workflow: FIXTURE, task_prefix: 'pick_')
    assert_equal %w[pick_color pick_flavor], pick.map { |e| e[:name] }

    none = run_task(:list_tasks, workflow: FIXTURE, compact: true, task_prefix: 'zzz_no_match')
    assert_equal [], none
  end

  def test_listing_deterministic_order
    first = run_task(:list_tasks, workflow: FIXTURE, compact: true)
    second = run_task(:list_tasks, workflow: FIXTURE, compact: true)
    assert_equal first, second
    assert_equal first, first.sort
    assert_equal first.sort.reverse, first.sort.reverse
  end

  def test_listing_byte_size_reduction
    full = JSON.generate(run_task(:list_tasks, workflow: FIXTURE))
    compact = JSON.generate(run_task(:list_tasks, workflow: FIXTURE, compact: true))
    filtered = JSON.generate(run_task(:list_tasks, workflow: FIXTURE, compact: true,
                                                           task_prefix: 'generated_step_5'))
    puts "list_tasks bytes: full=#{full.bytesize} compact=#{compact.bytesize} " \
         "filtered=#{filtered.bytesize} " \
         "(#{(compact.bytesize * 100.0 / full.bytesize).round(1)}% / " \
         "#{(filtered.bytesize * 100.0 / full.bytesize).round(1)}%)"
    assert compact.bytesize < full.bytesize / 5, 'compact mode must be a small fraction of full size'
    assert filtered.bytesize < compact.bytesize
    assert full.bytesize > 10_000, 'fixture must be large enough to demonstrate the reduction'
  end

  def test_task_inputs_reports_complete_contract
    result = run_task(:task_inputs, workflow: FIXTURE, task: 'pick_color')
    assert_equal 'pick_color', result[:task]
    color = result[:direct_inputs].find { |input| input[:name] == 'color' }
    assert_not_nil color, 'color input must be reported'
    assert_equal 'select', color[:type]
    assert_equal 'red', color[:default]
    assert_equal true, color[:required]
    assert_equal %w[red green blue], color[:select_options]

    flavor = result[:direct_inputs].find { |input| input[:name] == 'flavor' }
    assert_nil flavor, 'flavor belongs to pick_flavor, not pick_color'

    flavor_task = run_task(:task_inputs, workflow: FIXTURE, task: 'pick_flavor')
    flavor = flavor_task[:direct_inputs].find { |input| input[:name] == 'flavor' }
    assert_not_nil flavor
    assert_equal %w[vanilla chocolate strawberry], flavor[:select_options],
                 'positional-form declared choices must be reported too'
    assert_equal 'vanilla', flavor[:default]

    assert_instance_of Array, result[:recursive_inputs]
    status_task = run_task(:task_inputs, workflow: FIXTURE, task: 'report_status')
    assert_equal [], status_task[:direct_inputs]
  end

  def test_missing_task_diagnostic_is_bounded
    error = assert_raise(ParameterException) do
      run_task(:task_inputs, workflow: FIXTURE, task: 'no_such_task_exists')
    end
    message = error.message
    assert_include message, 'no_such_task_exists'
    assert_include message, FIXTURE
    assert_include message, 'compact'
    assert message.bytesize < 500, "diagnostic must stay bounded (#{message.bytesize} bytes)"
    assert !message.include?('generated_step_59'), 'diagnostic must not join every task name'
  end

  def test_missing_workflow_diagnostic_is_bounded
    result = run_task(:debug_task, workflow: 'C03NoSuchWorkflowAnywhere', task: 'pick_color',
                                    inputs: '{"color":"red"}')
    assert_equal 'error', result[:status]
    message = result[:error][:message]
    assert_include message, 'C03NoSuchWorkflowAnywhere'
    assert message.bytesize < 500, "diagnostic must stay bounded (#{message.bytesize} bytes)"
    assert_nil result[:job_path], 'no target job may be constructed'
  end

  # ------------------------------------------------------------- C-01 ----

  def test_debug_task_exported_json_string_success
    payload = dispatch_tool(:debug_task,
                            'workflow' => FIXTURE, 'task' => 'pick_color',
                            'inputs' => '{"color":"green"}')
    assert_equal 'done', payload['status']
    assert_equal 'picked:green', payload['output']
    assert_not_nil payload['job_path']
    assert_nil payload['error']
  end

  def test_debug_task_exported_malformed_json_is_actionable
    payload = dispatch_tool(:debug_task,
                            'workflow' => FIXTURE, 'task' => 'pick_color',
                            'inputs' => '{"color":')
    assert_equal 'error', payload['status']
    assert_equal 'ParameterException', payload['error']['class']
    assert_include payload['error']['message'], 'not valid JSON'
    assert_nil payload['job_path'], 'invalid inputs must not construct the target job'
  end

  def test_debug_task_exported_non_object_is_actionable
    payload = dispatch_tool(:debug_task,
                            'workflow' => FIXTURE, 'task' => 'pick_color',
                            'inputs' => '[1,2]')
    assert_equal 'error', payload['status']
    assert_equal 'ParameterException', payload['error']['class']
    assert_include payload['error']['message'], 'JSON object'
    assert_nil payload['job_path']
  end

  def test_debug_task_exported_missing_required_input
    payload = dispatch_tool(:debug_task,
                            'workflow' => FIXTURE, 'task' => 'pick_color',
                            'inputs' => '{}')
    assert_equal 'error', payload['status']
    assert_include payload['error']['message'], 'color'
    assert_include payload['error']['message'], 'required'
    assert_nil payload['job_path'], 'missing required input must not construct the target job'
  end

  def test_debug_task_exported_invalid_select_value
    payload = dispatch_tool(:debug_task,
                            'workflow' => FIXTURE, 'task' => 'pick_color',
                            'inputs' => '{"color":"turbo"}')
    assert_equal 'error', payload['status']
    message = payload['error']['message']
    assert_include message, 'color'
    assert_include message, 'turbo'
    assert_include message, 'red'
    assert_include message, 'green'
    assert_include message, 'blue'
    assert_nil payload['job_path'], 'invalid select value must not construct the target job'
  end

  def test_debug_task_exported_no_input_task
    payload = dispatch_tool(:debug_task,
                            'workflow' => FIXTURE, 'task' => 'report_status',
                            'inputs' => '{}')
    assert_equal 'done', payload['status']
    assert_equal 'fixture-ok', payload['output']
    assert_not_nil payload['job_path']
  end

  def test_debug_task_native_and_hash_equivalence
    string_result = run_task(:debug_task, workflow: FIXTURE, task: 'pick_color',
                                           inputs: '{"color":"blue"}', clean: true)
    hash_result = run_task(:debug_task, workflow: FIXTURE, task: 'pick_color',
                                         inputs: { color: 'blue' }, clean: true)
    assert_equal 'done', string_result[:status]
    assert_equal 'done', hash_result[:status]
    assert_equal string_result[:output], hash_result[:output]
    assert_equal string_result[:job_path], hash_result[:job_path],
                  'string and Hash inputs must resolve to the same job'

    payload = dispatch_tool(:debug_task,
                            'workflow' => FIXTURE, 'task' => 'pick_color',
                            'inputs' => { 'color' => 'blue' })
    assert_equal 'done', payload['status'], 'object-valued inputs work through the dispatch surface'
    assert_equal 'picked:blue', payload['output']
  end

  def test_debug_task_omitted_optional_inputs_still_distinct_from_empty
    omitted = run_task(:debug_task, workflow: FIXTURE, task: 'report_status')
    explicit = run_task(:debug_task, workflow: FIXTURE, task: 'report_status', inputs: '{}')
    assert_equal({}, omitted[:inputs])
    assert_equal({}, explicit[:inputs])
    assert_equal 'done', omitted[:status]
    assert_equal 'done', explicit[:status]
    assert_equal omitted[:job_path], explicit[:job_path],
                 'omitted inputs and explicit {} must be equivalent for an input-less task'
  end

  def test_job_info_and_job_status_share_normalized_parse_failure
    error = assert_raise(ParameterException) do
      run_task(:job_info, workflow: FIXTURE, task: 'pick_color', inputs: '{"color":')
    end
    assert_include error.message, 'not valid JSON'
    assert_not_kind_of JSON::ParserError, error, 'raw JSON::ParserError must not escape'

    error = assert_raise(ParameterException) do
      run_task(:job_status, workflow: FIXTURE, task: 'pick_color', inputs: '5')
    end
    assert_include error.message, 'JSON object'

    # through the exported dispatch surface the failure arrives as a
    # structured error message, not a crash
    payload = dispatch_tool(:job_info, 'workflow' => FIXTURE, 'task' => 'pick_color',
                                       'inputs' => '{"color":')
    assert_include payload['exception'].to_s, 'not valid JSON'
  end

  def test_clean_and_cache_replay_across_fresh_processes
    params = { workflow: FIXTURE, task: 'pick_color', inputs: '{"color":"red"}' }
    # A genuinely fresh child process per observation: cross-process cache
    # state proves cache_replay reads the persisted job, not in-process
    # memory, and clean forces recomputation in the child.
    first = fresh_debug_task(params.merge(clean: true))
    assert_equal false, first['cache_replay'], 'clean run recomputes in a fresh process'

    replay = fresh_debug_task(params)
    assert_equal true, replay['cache_replay'],
                 'second fresh process must observe the persisted done job as a cache replay'
    assert_equal 'picked:red', replay['output']

    recleaned = fresh_debug_task(params.merge(clean: true))
    assert_equal false, recleaned['cache_replay'], 'clean forces recompute again'
    assert_equal 'picked:red', recleaned['output']
  end

  private

  def fresh_debug_task(params)
    code = <<~RUBY
      require File.join(#{ROOT.inspect}, 'workflow')
      require 'json'
      step = ScoutCoder.job(:debug_task, nil, #{params.inspect})
      result = step.exec
      puts 'RESULT_JSON:' + JSON.generate(result)
    RUBY
    out, err, status = Open3.capture3({ 'BWRAP_PATH' => 'false' }, RbConfig.ruby, '-e', code, chdir: ROOT)
    assert status.success?, "fresh child failed: #{err[0, 500]}"
    line = out.lines.reverse.find { |l| l.start_with?('RESULT_JSON:') }
    assert_not_nil line, "fresh child produced no result marker: #{out[0, 300]}"
    JSON.parse(line.sub('RESULT_JSON:', ''))
  end
end
