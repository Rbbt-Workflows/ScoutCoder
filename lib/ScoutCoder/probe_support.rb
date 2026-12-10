# Shared runner for the `probe` path kind's `path_run` custom operation
# task (round 12, from the outcome-C engine-contract investigation —
# tmp/notes/round12-engine-contract.md).
#
# ONE runner, two entry surfaces (mirroring TestFileSupport):
#   * the custom path operation `run` on the probe kind
#     (operations table in lib/ScoutCoder/path_kinds/probe.rb)
#
# CONTRACT: unsandboxed execution of TRUSTED code. A probe is a Ruby
# snippet for investigating the Scout framework itself; the fresh child
# process runs it with the invoking user's privileges. There is NO OS
# sandbox and no bwrap — that is the point: probes may exercise Scout
# naturally, including loading a workflow that imports files outside any
# Workspace sandbox grant (the motivating case). Expose this runner only
# to agents that may already execute trusted Ruby in this checkout.
#
# Child discipline (identical to TestFileSupport.run_child):
#   fresh Ruby child; preloads the OWNING checkout's workflow.rb (the
#   same anchor contract: ScoutCoder.child_checkout — PATH_KIND_PROJECT_ROOT
#   override, owner-of-the-resolved-file marker climb, pinned kind root,
#   structural PATH_KIND_ROOT fallback) before `load`ing the probe;
#   process-group + TERM/10s-grace/KILL; per-probe timeout 1..3600
#   (default 120).
#
# Syntax gate BEFORE execution: RubyVM::AbstractSyntaxTree.parse (the
# same in-process AST mechanism the task/python_task kinds use; the
# EntityDefinitionSupport.compile! precedent uses Ripper.sexp — either is
# AST-only, zero side effects). A syntax failure means the probe is
# saved-but-not-executed and is reported as such, never raised past the
# caller as a raw error.
#
# Failure normalization (round-12 surprise 3): non-Scout exceptions from
# handlers escape the agent tool wrapper raw, so every failure path here
# returns a structured envelope or raises a Scout ParameterException —
# never a raw Ruby exception.
require 'fileutils'
require 'open3'
require 'rbconfig'
require_relative 'native_child'

module ScoutCoder
  module ProbeSupport
    PROBE_TIMEOUT = 120
    TERM_GRACE = 10
    MIN_TIMEOUT = 1
    MAX_TIMEOUT = 3600

    class << self
      # ------------------------------------------------------------------
      # Entry for both surfaces: run one probe file.
      #
      #   agent   : the engine agent (or the agent stand-in) supplying
      #             resolve_path for the probe kind — used only for the
      #             child-checkout anchor's pinned-root fallback.
      #   target  : the RESOLVED absolute probe path.
      #   args    : {'timeout_seconds' => Integer} (optional)
      #
      # Returns a result Hash (never raises on probe failure):
      #   'kind' 'op' 'path' 'timeout_seconds' 'runner'
      #   'workflow_loaded'  -> the checkout whose workflow.rb the child
      #                         preloaded (anchor contract)
      #   'exit_class'       -> 'completed' | 'raised' | 'load_error' | 'timeout'
      #   'exit_status'      -> Integer or nil (timeout)
      #   'duration_seconds' -> Float
      #   'stdout' 'stderr'  -> captured streams
      # ------------------------------------------------------------------
      def run_for_agent(agent, target, args)
        raise ParameterException, "probe does not exist: #{target}" unless File.file?(target.to_s)
        timeout = normalize_timeout(args['timeout_seconds'])
        saved_kind = Thread.current[:scoutcoder_probe_kind]
        Thread.current[:scoutcoder_probe_kind] =
          (args['kind'] || saved_kind || dispatched_kind_name(agent, target))
        begin
          run_for_agent_with_kind(agent, target, args, timeout)
        ensure
          Thread.current[:scoutcoder_probe_kind] = saved_kind
        end
      end

      def dispatched_kind_name(agent, target)
        return 'probe' unless agent.respond_to?(:path_kind_definition)
        kind_for_target(agent, target)
      end

      def run_for_agent_with_kind(agent, target, args, timeout)
        location, path = probe_address(agent, target, args)
        checkout = child_checkout_for(target, agent)

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        out, err, status, timed_out, load_stage, phase = NativeChild.run_workflow_file(target.to_s, checkout: checkout, timeout_seconds: timeout.to_i)
        duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        exit_class =
          if timed_out
            'timeout'
          elsif status.nil?
            'execution_error'
          elsif status.signaled?
            'signaled'
          elsif load_stage != 'workflow_loaded'
            'load_error'
          elsif !%w[artifact_load_started artifact_returned].include?(phase)
            'execution_error'
          elsif status.success?
            'completed'
          else
            'raised'
          end

        {'kind' => 'probe', 'op' => 'run',
         'path' => path, 'location' => location,
         'registered_kind' => Thread.current[:scoutcoder_probe_kind],
         'target' => target.to_s,
         'workflow_loaded' => checkout.to_s,
         'workflow_load_status' => load_stage,
         'artifact_load_status' => phase,
         'executed' => %w[artifact_load_started artifact_returned].include?(phase),
         'execution_environment' => 'trusted_native_child',
         'signal' => status&.termsig,
         'timeout_seconds' => timeout,
         'exit_class' => exit_class,
         'exit_status' => status ? status.exitstatus : nil,
         'duration_seconds' => (duration * 10).round / 10.0,
         'runner' => "ruby -e <loader> #{File.basename(target.to_s)}",
         'stdout' => out,
         'stderr' => err}
      rescue ParameterException
        raise
      rescue StandardError => e
        # Failure normalization: a runner-side infrastructure error is a
        # Scout parameter error, never a raw exception through the tool
        # wrapper (round-12 surprise 3).
        raise ParameterException, "path_run failed: #{e.class}: #{NativeChild.concise_error(e.message)}"
      end

      # Syntax gate: AST-only parse, never executes. Returns the message
      # String on failure, nil when the source parses.
      def syntax_error_in(source)
        RubyVM::AbstractSyntaxTree.parse(source)
        nil
      rescue SyntaxError => e
        e.message.to_s.lines.first.to_s.strip
      end

      # Validate a caller-supplied timeout against the declared bounds;
      # returns the Integer (default PROBE_TIMEOUT) or raises.
      def normalize_timeout(value)
        return PROBE_TIMEOUT if value.nil?
        n = begin
          Integer(value).tap { |integer| raise ArgumentError if value.is_a?(Numeric) && value != integer }
        rescue ArgumentError, TypeError
          nil
        end
        if n.nil?
          raise ParameterException, "timeout_seconds must be an integer (#{MIN_TIMEOUT}..#{MAX_TIMEOUT}): #{value.inspect}"
        end
        unless (MIN_TIMEOUT..MAX_TIMEOUT).cover?(n)
          raise ParameterException, "timeout_seconds must be between #{MIN_TIMEOUT} and #{MAX_TIMEOUT} seconds: #{n}"
        end
        n
      end

      # ------------------------------------------------------------------
      # Custom-operation dispatch (the outcome-C channel). The engine has
      # already resolved and :read-authorized the target; `args` carries
      # the remaining custom-operation inputs ('source',
      # 'timeout_seconds'). With `source`: save first (never reverted on
      # failure), syntax-check, then execute, reporting saved/syntax/
      # execution as INDEPENDENT outcomes. Without: re-execute the
      # existing probe, reporting the execution outcome in the same shape.
      # ------------------------------------------------------------------
      def dispatch(agent, target, args)
        source = args['source']
        unless source.nil?
          location, path = probe_address(agent, target, args)
          # The dispatched-kind thread-local is set by the operation
          # wrapper BEFORE dispatch; args['kind'] is absent there (the
          # engine's installed callable deletes it), present only on the
          # task surface and direct calls. The wrapper does NOT know the
          # dispatched kind either (path_dispatch strips it), so when no
          # hint is present the write derives the kind from the
          # ENGINE-RESOLVED target the wrapper received — the sandbox-copy
          # regime (differently named kind with its own pinned root) then
          # writes into its own tree, exactly like the resolve hook would.
          kind = (Thread.current[:scoutcoder_probe_kind] ||
                  args['kind'] ||
                  kind_for_target(agent, target)).to_s
          agent.path_kind_definition(kind)
          write_and_run(agent, path, location, source, args.merge('kind' => kind), target: target)
        else
          # A saved probe may have been edited since its last run.
          # Check the actual source before loading the owner.
          normalize_timeout(args['timeout_seconds'])
          raise ParameterException, "probe does not exist: #{target}" unless File.file?(target.to_s)
          location, path = probe_address(agent, target, args)
          source = File.read(target.to_s)
          error = source.strip.empty? ? 'probe source must be non-empty' : syntax_error_in(source)
          if error
            return {'kind' => 'probe', 'op' => 'run', 'path' => path, 'location' => location,
                    'target' => target.to_s, 'syntax_ok' => false, 'syntax_error' => error,
                    'executed' => false, 'exit_class' => 'skipped_syntax_error',
                    'stdout' => '', 'stderr' => '', 'exit_status' => nil}
          end
          run_for_agent(agent, target, args).merge('syntax_ok' => true)
        end
      rescue ParameterException
        raise
      rescue SystemCallError, IOError => error
        raise ParameterException, "path_run failed: #{error.class}: #{NativeChild.concise_error(error.message)}"
      end

      # ------------------------------------------------------------------
      # Create-and-run (the outcome-C channel): when the caller supplies
      # `source`, save it to the probe file FIRST (a runtime failure never
      # reverts or deletes the saved source), syntax-check it, then
      # execute — reporting saved / syntax / execution as INDEPENDENT
      # outcomes.
      # ------------------------------------------------------------------
      # Derive the DISPATCHED kind from the thread-local the operation
      # wrapper sets (the engine strips 'kind' from args before calling
      # the implementation — path_install_custom_tools' callable deletes
      # it). Falls back to args['kind'] (task surface, direct calls) and
      # 'probe'. A differently-named sandbox copy (the regression suite's
      # probe_kind!) then writes into ITS OWN pinned root, exactly the
      # round-11 convention of the test_file resolve/list hooks.
      def dispatched_kind(agent, args)
        candidate = (Thread.current[:scoutcoder_probe_kind] ||
                     args['kind'] || 'probe').to_s
        agent.path_kind_definition(candidate)
        candidate
      end

      # The engine strips 'kind' from args before invoking a :full custom
      # handler, so the thread-local above is the only channel that names
      # the DISPATCHED kind there. When it is unset AND args carries no
      # 'kind' (task surface on a real agent), derive the kind from the
      # resolved target's containing pinned root. Ambiguous registrations
      # are rejected instead of selecting the first (possibly wrong) grant.
      def kind_for_target(agent, target)
        return 'probe' unless agent.respond_to?(:path_kind_registry)
        absolute = File.expand_path(target.to_s)
        candidates = agent.path_kind_registry.keys.select do |candidate|
          definition = agent.path_kind_definition(candidate)
          next false unless definition.dig('operations', 'path_run') && definition['locations'] == ['tmp']
          root = definition.fetch('roots').fetch('tmp')
          absolute.start_with?(File.expand_path(root.to_s) + File::SEPARATOR)
        end
        unless candidates.length == 1
          raise ParameterException, "path_run: cannot identify a unique probe registration for #{target} (#{candidates.length} matches)"
        end
        candidates.first
      end

      def probe_address(agent, target, args)
        kind = (Thread.current[:scoutcoder_probe_kind] || args['kind'] || kind_for_target(agent, target)).to_s
        definition = agent.path_kind_definition(kind)
        location = (args['location'] || definition.fetch('default_location')).to_s
        root = definition.fetch('roots').fetch(location)
        root = root.to_s.start_with?('/') ? root.to_s : Path.setup(root.to_s).find(:current).to_s
        prefix = File.expand_path(root) + File::SEPARATOR
        absolute = File.expand_path(target.to_s)
        unless absolute.start_with?(prefix)
          raise ParameterException, "probe target is outside the registered #{location} root: #{target}"
        end
        [location, absolute.delete_prefix(prefix).delete_suffix('.rb')]
      end

      def write_and_run(agent, path, location, source, args, target: nil)
        normalize_timeout(args['timeout_seconds'])
        raise ParameterException, 'probe source must be non-empty' if source.to_s.strip.empty?

        kind = dispatched_kind(agent, args)
        target ||= agent.resolve_path(kind, path, location)
        # The custom operation was authorized for reading; creating or
        # overwriting source additionally requires write authorization.
        agent.path_authorize!(kind, target, location, mode: :write)

        FileUtils.mkdir_p(File.dirname(target.to_s))
        File.write(target.to_s, source)
        saved = {'saved' => true, 'target' => target.to_s}

        syntax = syntax_error_in(source)
        if syntax
          return {'kind' => 'probe', 'op' => 'run', 'path' => path,
                  'location' => location, 'registered_kind' => kind}.merge(saved)
                     .merge('syntax_ok' => false, 'syntax_error' => syntax,
                            'executed' => false,
                            'execution' => {'exit_class' => 'skipped_syntax_error',
                                            'stdout' => '', 'stderr' => '',
                                            'exit_status' => nil})
        end

        execution = run_for_agent(agent, target, args)
        {'kind' => 'probe', 'op' => 'run', 'path' => path,
         'location' => location, 'registered_kind' => kind}.merge(saved)
            .merge('syntax_ok' => true, 'executed' => execution['executed'], 'execution' => execution)
      rescue ParameterException
        raise
      rescue StandardError => e
        raise ParameterException, "path_run failed: #{e.class}: #{NativeChild.concise_error(e.message)}"
      end

      private

      # Anchor contract (see ScoutCoder.child_checkout in
      # path_kinds/test_file.rb): the child preloads the workflow.rb of
      # the project checkout that OWNS the resolved probe file.
      def child_checkout_for(target, agent, resolve_kind = nil)
        resolve_kind = dispatched_kind(agent, 'kind' => resolve_kind) if resolve_kind
        pinned = agent.respond_to?(:path_kind_definition) ?
                   (agent.path_kind_definition(resolve_kind || Thread.current[:scoutcoder_probe_kind] || 'probe') rescue nil) : nil
        pinned_root = pinned.is_a?(Hash) && pinned['roots'].is_a?(Hash) ?
                        pinned['roots']['tmp'] : nil
        # A probe kind copy may carry an explicit project_root (the smoke
        # convention, task.rb): the child MUST chdir there so its
        # `require './workflow'` resolves in the REAL checkout even when
        # the kind roots point at a sandbox (the regression suite).
        explicit = pinned.is_a?(Hash) ? pinned['project_root'] : nil
        return Path.setup(explicit.to_s) if explicit && File.directory?(explicit.to_s)
        if ScoutCoder.respond_to?(:child_checkout)
          ScoutCoder.child_checkout(file: target, pinned_root: pinned_root)
        else
          ScoutCoder::PATH_KIND_ROOT
        end
      end

    end
  end
end
