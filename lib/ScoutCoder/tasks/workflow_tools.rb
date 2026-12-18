require 'json'
require_relative '../native_child'

module ScoutCoder

  # Small task-inspection and execution surface for workflows available to Scout.
  # Keep this independent of WorkflowCoder: ScoutCoder jobs are resolved through
  # Workflow.require_workflow and run using the workflow's normal Step API.
  helper :managed_workflow do |workflow|
    raise ParameterException, 'workflow is required' if workflow.nil? || workflow.to_s.strip.empty?
    return ScoutCoder if workflow.to_s == 'ScoutCoder'
    loaded = Workflow.workflows.find { |candidate| candidate.to_s == workflow.to_s }
    return loaded if loaded

    # A workflow object may already be registered under a namespace-qualified
    # name while callers use its checkout's short directory name. Prefer the
    # existing checkout before asking Workflow to autoload by constant name.
    candidate_path = File.expand_path(workflow.to_s)
    if !File.exist?(candidate_path)
      project_root = File.expand_path('../../..', __dir__)
      local_candidate = File.join(project_root, 'tmp', 'workflows', workflow.to_s)
      candidate_path = local_candidate if File.directory?(local_candidate)
    end
    workflow_file = File.directory?(candidate_path) ? File.join(candidate_path, 'workflow.rb') : candidate_path
    if File.file?(workflow_file)
      require 'pathname'
      candidate_root = File.dirname(workflow_file)
      loaded_from_root = Workflow.workflows.find do |candidate|
        candidate.respond_to?(:libdir) && candidate.libdir && candidate_root == File.expand_path(candidate.libdir.to_s)
      end
      return loaded_from_root if loaded_from_root
      return Workflow.require_workflow_file(Pathname.new(workflow_file))
    end
    loaded = Workflow.workflows.find { |candidate| candidate.to_s == workflow.to_s }
    return loaded if loaded
    Misc.with_env('SCOUT_WORKFLOW_AUTOINSTALL', 'false') { Workflow.require_workflow(workflow.to_s) }
  end

  # Bounded wrapper around managed_workflow: keeps the resolution order in
  # managed_workflow intact, but turns resolution failures into a concise
  # ParameterException naming the workflow, so callers never see a raw or
  # unbounded engine error for a missing or unavailable workflow.
  helper :bounded_workflow do |workflow|
    raise ParameterException, 'workflow is required' if workflow.nil? || workflow.to_s.strip.empty?
    begin
      managed_workflow(workflow)
    rescue ScoutException, RuntimeError, ScriptError => error
      message = error.message.to_s
      message = "#{message[0, 200]}..." if message.length > 200
      raise ParameterException, "Workflow '#{workflow}' is not available to ScoutCoder: #{message}. Known workflows are already-loaded ones, an existing workflow file or directory path, or tmp/workflows/<name> under the project root."
    end
  end

  helper :managed_task do |workflow, task|
    wf = bounded_workflow(workflow)
    name = task.to_s
    raise ParameterException, 'task is required' if name.strip.empty?
    unless wf.tasks.include?(name.to_sym)
      available = wf.tasks.keys.sort_by(&:to_s).collect(&:to_s)
      excerpt = available.first(10).join(', ')
      excerpt = "#{excerpt}, ... (#{available.length} tasks total)" if available.length > 10
      raise ParameterException, "Task '#{name}' not found in workflow '#{workflow}'. Tasks: #{excerpt}. Use list_tasks with compact: true or task_prefix to enumerate them."
    end
    [wf, wf.tasks[name.to_sym]]
  end

  helper :managed_inputs do |inputs|
    if inputs.nil?
      {}
    elsif String === inputs
      begin
        parsed = JSON.parse(inputs)
      rescue JSON::ParserError => error
        raise ParameterException, "inputs is not valid JSON (#{error.message.to_s[0, 120]}). Pass a JSON object string mapping task input names to values, e.g. {\"input_name\": \"value\"}."
      end
      raise ParameterException, "inputs must be a JSON object mapping task input names to values, e.g. {\"input_name\": \"value\"}; got #{parsed.class} instead" unless Hash === parsed
      parsed.each_with_object({}) { |(key, value), result| result[key.to_sym] = value }
    elsif Hash === inputs
      inputs.each_with_object({}) { |(key, value), result| result[key.to_sym] = value }
    else
      raise ParameterException, "inputs must be a JSON object string or a Hash mapping task input names to values; got #{inputs.class} instead"
    end
  end

  helper :describe_task_input do |input|
    name, type, description, default, options = input
    info = { name: name.to_s, type: type.to_s, description: description.to_s,
             default: default, required: !!(Hash === options && options[:required]) }
    choices = declared_select_options(type, options)
    info[:select_options] = choices unless choices.nil?
    info
  end

  # Declared enum choices for :select inputs. The fifth element of an input
  # tuple holds either an options Hash (with :select_options) or the literal
  # choices Array when declared positionally:
  #   input :mode, :select, 'pick one', nil, %w[fast slow]
  helper :declared_select_options do |type, options|
    return nil unless type.to_s == 'select'
    if Hash === options
      options[:select_options]
    elsif Array === options
      options
    end
  end

  helper :task_source_location do |callable|
    location = callable.source_location if callable.respond_to?(:source_location)
    if location && location.length >= 2
      { path: location[0].to_s, line: location[1] }
    else
      { path: nil, line: nil }
    end
  end

  helper :task_dependency_metadata do |definition|
    if definition.respond_to?(:deps)
      (definition.deps || []).map do |workflow, task_name, options, block, _original_args|
        if block
          { kind: 'dynamic', static: false, source: task_source_location(block) }
        else
          { kind: 'static', static: true,
            workflow: (workflow.name.to_s if workflow && workflow.respond_to?(:name)),
            task: (task_name.to_s if task_name), options: options || {} }
        end
      end
    else
      []
    end
  end


  # Bounded pre-job validation against the task's own declared contract (the
  # same input tuples describe_task_input reports): required inputs must be
  # provided, provided names must be declared, and declared select choices
  # must be respected. Raises ParameterException before any target job is
  # built; the engine itself only checks required-input presence.
  helper :check_task_inputs do |definition, task, provided|
    declared = {}
    (definition.recursive_inputs || []).each { |input| declared[input.first.to_s] = describe_task_input(input) }
    (definition.inputs || []).each { |input| declared[input.first.to_s] = describe_task_input(input) }
    # The engine accepts a value under the task's own name to name the job.
    declared[task.to_s] ||= describe_task_input([task, :string, 'job name', nil, nil])

    missing = declared.values.select { |info| info[:required] && provided[info[:name].to_sym].nil? }
    unless missing.empty?
      names = missing.collect { |info| "'#{info[:name]}'" }.join(', ')
      raise ParameterException, "Missing required input#{missing.length > 1 ? 's' : ''} #{names} for task '#{task}'"
    end

    unknown = provided.keys.collect(&:to_s).reject { |key| declared.key?(key) }
    unless unknown.empty?
      known = declared.keys.sort
      excerpt = known.first(10).join(', ')
      excerpt = "#{excerpt}, ... (#{known.length} declared total)" if known.length > 10
      raise ParameterException, "Unknown input#{unknown.length > 1 ? 's' : ''} #{unknown.collect { |key| "'#{key}'" }.join(', ')} for task '#{task}'. Declared inputs: #{excerpt}"
    end

    provided.each do |key, value|
      info = declared[key.to_s]
      next unless info
      choices = info[:select_options]
      next unless Array === choices && !choices.empty?
      next if choices.any? { |choice| choice.to_s == value.to_s }
      excerpt = choices.first(10).collect { |choice| "'#{choice}'" }.join(', ')
      excerpt = "#{excerpt}, ..." if choices.length > 10
      raise ParameterException, "Invalid value '#{value}' for select input '#{info[:name]}' of task '#{task}'. Valid choices: #{excerpt}"
    end
  end

  input :workflow, :string, 'Workflow name or checkout path to inspect', nil, required: true, nofile: true
  input :compact, :boolean, 'Return only the sorted task names, without descriptions, input contracts or dependency metadata', false
  input :task_prefix, :string, 'Only include task names starting with this prefix', nil, nofile: true
  task :list_tasks => :json do |workflow, compact, task_prefix|
    wf = bounded_workflow(workflow)
    pairs = wf.tasks.sort_by { |name, _task| name.to_s }
    unless task_prefix.nil? || task_prefix.to_s.empty?
      pairs = pairs.select { |name, _task| name.to_s.start_with?(task_prefix.to_s) }
    end
    if compact
      pairs.collect { |name, _task| name.to_s }
    else
      exported = wf.all_exports.map(&:to_s)
      pairs.map do |name, definition|
        dependencies = task_dependency_metadata(definition)
        { name: name.to_s, description: definition.description.to_s,
          type: definition.type.to_s,
          declared_export: exported.include?(name.to_s),
          inputs: (definition.inputs || []).map { |input| describe_task_input(input) },
          source: task_source_location(definition),
          dependencies: {
            static_declarations: dependencies.select { |dependency| dependency[:static] },
            dynamic_block_present: dependencies.any? { |dependency| dependency[:kind] == 'dynamic' },
            supported: definition.respond_to?(:deps)
          } }
      end
    end
  end

  input :workflow, :string, 'Workflow name or checkout path', nil, nofile: true
  input :task, :string, 'Task name', nil, nofile: true
  task :task_inputs => :json do |workflow, task|
    wf, definition = managed_task(workflow, task)
    { workflow: wf.to_s, task: task.to_s, description: definition.description.to_s,
      result_type: definition.type.to_s,
      declared_export: wf.all_exports.any? { |name| name.to_s == task.to_s },
      direct_inputs: (definition.inputs || []).map { |input| describe_task_input(input) },
      recursive_inputs: (definition.recursive_inputs || []).map { |input| describe_task_input(input) } }
  end

  input :workflow, :string, 'Workflow name or checkout path', nil, nofile: true
  input :task, :string, 'Task name', nil, nofile: true
  task :task_code => :json do |workflow, task|
    wf, definition = managed_task(workflow, task)
    source = task_source_location(definition)
    path = source[:path]
    content = nil
    unavailable_reason = nil
    if path && File.file?(path)
      begin
        content = File.read(path)
      rescue StandardError => error
        unavailable_reason = "source file could not be read: #{error.message}"
      end
    else
      unavailable_reason = 'source file location is unavailable or does not identify a file'
    end
    { workflow: wf.to_s, task: task.to_s, source_path: path,
      definition_line: source[:line], text_scope: (content ? 'entire_file' : nil),
      source_text: content, unavailable_reason: unavailable_reason }
  end

  input :workflow, :string, 'Workflow name or checkout path', nil, nofile: true
  input :task, :string, 'Task name', nil, nofile: true
  task :task_dependencies => :json do |workflow, task|
    wf, definition = managed_task(workflow, task)
    dependencies = task_dependency_metadata(definition)
    dynamic = dependencies.select { |dependency| dependency[:kind] == 'dynamic' }
    { workflow: wf.to_s, task: task.to_s,
      static_declarations: dependencies.select { |dependency| dependency[:static] },
      dynamic_dependency_block_present: !dynamic.empty?, dynamic_blocks: dynamic,
      dynamic_list_is_complete: false,
      unsupported: !definition.respond_to?(:deps) }
  end

  input :workflow, :string, 'Workflow name or checkout path', nil, nofile: true
  input :task, :string, 'Task name', nil, nofile: true
  input :inputs, :text, 'JSON object string mapping task input names to values, e.g. {"input_name": "value"}', {}
  input :clean, :boolean, 'Explicitly clean a persisted target job before execution; never applicable to exec-exported live operations', false
  task :debug_task => :json do |workflow, task, inputs, clean|
    result = { workflow: workflow.to_s, task: task.to_s, inputs: {}, status: 'error',
               output: nil, job_path: nil, short_path: nil, time_elapsed: nil, total_time_elapsed: nil, cache_replay: nil, execution_mode: nil, error: nil }
    begin
      wf, definition = managed_task(workflow, task)
      provided = managed_inputs(inputs)
      result[:inputs] = provided.each_with_object({}) { |(key, value), hash| hash[key.to_s] = value }
      check_task_inputs(definition, task, provided)
      # Use the same execution distinction as LLM.call_workflow: the
      # workflow's export declaration, not a local list of task names.
      # An exec-exported operation has no persisted result to replay or clean.
      live = wf.exec_exports.include?(task.to_sym)
      result[:execution_mode] = live ? 'live_exec' : 'persisted_job'
      if live && clean
        raise ParameterException, 'clean is not applicable to an exec-exported operation'
      end
      step = wf.job(task.to_sym, nil, provided)
      if live
        result[:output] = step.exec
        result[:status] = 'done'
        result[:cache_replay] = false
      else
        result[:job_path] = step.path.to_s if step.respond_to?(:path)
        result[:short_path] = step.short_path.to_s if step.respond_to?(:short_path)
        previously_done = step.respond_to?(:done?) && step.done?
        step.clean if clean && step.respond_to?(:clean)
        previously_done = false if clean
        result[:cache_replay] = !!previously_done
        result[:output] = step.run
        info = step.info rescue {}
        result[:status] = (info[:status] || (step.done? ? 'done' : 'unknown')).to_s
        result[:time_elapsed] = info[:time_elapsed]
        result[:total_time_elapsed] = info[:total_time_elapsed]
      end
    rescue StandardError => error
      result[:error] = { class: error.class.name, message: ScoutCoder::NativeChild.concise_error(error.message) }
      begin
        # A stale successful job receipt must not mask a failed invocation.
        result[:job_status] = step.info[:status].to_s if result[:execution_mode] == 'persisted_job' && step && step.info[:status]
        result[:status] = 'error'
      rescue StandardError
      end
    end
    result
  end

  input :workflow, :string, 'Workflow name or checkout path', nil, nofile: true
  input :task, :string, 'Task name', nil, nofile: true
  input :inputs, :text, 'JSON object string mapping task input names to values, e.g. {"input_name": "value"}', {}
  task :job_info => :json do |workflow, task, inputs|
    wf, _definition = managed_task(workflow, task)
    step = wf.job(task.to_sym, nil, managed_inputs(inputs))
    info = step.info rescue {}
    { workflow: workflow.to_s, task: task.to_s, job_path: step.path.to_s,
      short_path: step.short_path.to_s,
      info_path: (step.info_file.to_s if step.respond_to?(:info_file)),
      status: (info[:status] || (step.done? ? 'done' : 'not_run')).to_s,
      time_started: info[:started], time_done: info[:done],
      messages: info[:messages] || [], exception: info[:exception] }
  end

  input :workflow, :string, 'Workflow name or checkout path', nil, nofile: true
  input :task, :string, 'Task name', nil, nofile: true
  input :inputs, :text, 'JSON object string mapping task input names to values, e.g. {"input_name": "value"}', {}
  task :job_status => :json do |workflow, task, inputs|
    wf, _definition = managed_task(workflow, task)
    step = wf.job(task.to_sym, nil, managed_inputs(inputs))
    info = step.info rescue {}
    { workflow: workflow.to_s, task: task.to_s, job_path: step.path.to_s,
      short_path: step.short_path.to_s,
      status: (info[:status] || (step.done? ? 'done' : 'not_run')).to_s,
      running: (info[:status].to_s == 'running'),
      time_started: info[:started], time_done: info[:done],
      exception: info[:exception] }
  end

  export_exec :list_tasks, :task_inputs, :task_code, :task_dependencies
  export_exec :debug_task, :job_info, :job_status
end
