require 'fileutils'
require 'json'
require 'rbconfig'
require 'tmpdir'

# ScoutCoder: native_child lives under lib/ScoutCoder/. The task file is
# loaded from share/tasks while it is a draft and from lib/ScoutCoder/tasks
# once promoted; resolve the support file in both locations.
support = File.expand_path('../native_child', __dir__)
support = File.expand_path('../../lib/ScoutCoder/native_child', __dir__) unless File.file?(support)
require support if File.file?(support)

module ScoutCoder
  module DevelopAgent
    module_function

    def name_pattern
      /\A[A-Z][A-Za-z0-9_]*\z/
    end

    def default_timeout_seconds
      3600
    end

    def project_root
      current = File.expand_path(Dir.pwd)
      loop do
        return File.realpath(current) if File.file?(File.join(current, 'workflow.rb'))
        parent = File.dirname(current)
        break if parent == current
        current = parent
      end
      File.expand_path(Dir.pwd)
    end

    def validate_agent_name!(agent_name)
      name = agent_name.to_s.strip
      raise ParameterException, 'agent_name is required' if name.empty?
      unless name.match?(name_pattern)
        raise ParameterException,
              "agent_name must be a single CamelCase workflow name matching #{name_pattern.source} (got #{agent_name.inspect})"
      end
      name
    end

    def workflow_source(agent_name)
      name = validate_agent_name!(agent_name)
      <<~RUBY
        require 'scout'
        require 'scout-ai'
        require 'scout/workflow/python'

        Misc.add_libdir if __FILE__ == $PROGRAM_NAME

        module #{name}
          extend Workflow
        end

        #{name}.extend LiveWorkflow
        #{name}.extend PythonWorkflow
      RUBY
    end

    def prepare_agent_dir(root, agent_name)
      name = validate_agent_name!(agent_name)
      agent_dir = File.join(root, 'Agent', name)
      workflow_file = File.join(agent_dir, 'workflow.rb')

      if File.exist?(agent_dir)
        raise ParameterException, "Agent path #{agent_dir} exists but is not a directory" unless File.directory?(agent_dir)
        unless File.file?(workflow_file)
          raise ParameterException,
                "Agent directory #{agent_dir} exists but has no workflow.rb; existing directory content is not overridden"
        end
        return {agent_dir: agent_dir, workflow_file: workflow_file, created: false}
      end

      FileUtils.mkdir_p(agent_dir)
      File.write(workflow_file, workflow_source(name))
      {agent_dir: agent_dir, workflow_file: workflow_file, created: true}
    end

    def child_script
      <<~'RUBY'
        require 'json'
        require 'scout'
        require 'scout-ai'

        payload_path, result_path = ARGV
        payload = JSON.parse(File.read(payload_path))
        prompt = payload.fetch('prompt')

        begin
          agent = LLM.load_agent('ScoutCoder')
          agent.start
          agent.user(prompt)
          response = agent.chat
          final = (agent.answer rescue nil)
          final = response if final.nil? || final.to_s.strip.empty?
          result = {
            'ok' => true,
            'final_message' => final.to_s,
            'cwd' => Dir.pwd,
            'workflow' => (agent.workflow&.name.to_s rescue nil)
          }
        rescue Exception => error
          result = {
            'ok' => false,
            'error' => "#{error.class}: #{error.message}",
            'backtrace' => (error.backtrace || []).first(15)
          }
        end

        File.write(result_path, JSON.generate(result))
        exit(result['ok'] ? 0 : 1)
      RUBY
    end

    def timeout_seconds
      raw = ENV['SCOUTCODER_DEVELOP_AGENT_TIMEOUT']
      return default_timeout_seconds if raw.nil? || raw.to_s.strip.empty?
      value = Integer(raw)
      raise ArgumentError unless value > 0
      value
    rescue ArgumentError
      default_timeout_seconds
    end

    def concise_tail(text, limit = 800)
      text = text.to_s.strip
      return '' if text.empty?
      text = text[-limit..] || text
      "\n#{text}"
    end

    def run_child(agent_dir, prompt)
      limit = timeout_seconds
      Dir.mktmpdir('develop_agent') do |work_dir|
        payload_path = File.join(work_dir, 'payload.json')
        result_path = File.join(work_dir, 'result.json')
        File.write(payload_path, JSON.generate('prompt' => prompt.to_s))

        stdout, stderr, status, timed_out = NativeChild.run(
          RbConfig.ruby, '-e', child_script, payload_path, result_path,
          chdir: agent_dir, timeout_seconds: limit
        )

        if timed_out
          raise ScoutException, "develop_agent: ScoutCoder agent in #{agent_dir} timed out after #{limit} seconds#{concise_tail(stderr)}"
        end

        unless File.file?(result_path) && File.size(result_path) > 0
          status_text = status ? status.to_s : 'unknown status'
          detail = stderr.to_s.strip.empty? ? stdout : stderr
          raise ScoutException, "develop_agent: ScoutCoder agent in #{agent_dir} exited without a result (#{status_text})#{concise_tail(detail)}"
        end

        result = JSON.parse(File.read(result_path))
        unless result['ok']
          backtrace = Array(result['backtrace']).first(5)
          hint = backtrace.empty? ? '' : "\n#{backtrace.join("\n")}"
          raise ScoutException, "develop_agent: ScoutCoder agent in #{agent_dir} failed: #{result['error']}#{hint}"
        end

        final = result['final_message'].to_s
        raise ScoutException, "develop_agent: ScoutCoder agent in #{agent_dir} returned an empty final message" if final.strip.empty?
        final
      end
    rescue JSON::ParserError => error
      raise ScoutException, "develop_agent: Could not parse ScoutCoder agent result in #{agent_dir}: #{error.message}"
    end

    def execute(root:, agent_name:, prompt:, runner: nil)
      text = prompt.to_s
      raise ParameterException, 'prompt is required' if text.strip.empty?
      plan = prepare_agent_dir(root, agent_name)
      runner ||= method(:run_child)
      runner.call(plan[:agent_dir], text)
    end
  end

  # Promoted task: documentation lives in README.md (## develop_agent), not desc.
  input :agent_name, :string, 'CamelCase name of the Agent directory and workflow to develop', nil, required: true, nofile: true
  input :prompt, :string, 'Plain-text prompt for the new ScoutCoder agent', nil, required: true, nofile: true
  task :develop_agent => :text do |agent_name, prompt|
    root = ScoutCoder::DevelopAgent.project_root
    ScoutCoder::DevelopAgent.execute(root: root, agent_name: agent_name, prompt: prompt)
  end
  export_exec :develop_agent
end
