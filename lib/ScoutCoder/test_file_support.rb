# Shared runner for the `test_file` path kind and the `path_run` ScoutCoder
# task (round 9, research/test-file-path-kind-guide.md §5-§6).
#
# ONE runner, two entry surfaces:
#   * the custom path operation `path_run` on the test_file kind
#     (operations table in path_kinds/test_file.rb), and
#   * the ScoutCoder task `path_run` in tasks/test_runner_tools.rb.
#
# Every file runs in a FRESH child process
# (`RbConfig.ruby -I <checkout>/lib -e LOADER <file>`, chdir: the checkout
# root) with the loader used by every other fresh-process runner in this
# repo:
#   $LOAD_PATH.unshift(File.expand_path("lib", Dir.pwd)); require "./workflow"; load ARGV.fetch(0)
# so the test file sees the loaded workflow (LiveWorkflow live-loads every
# share/ draft) and then itself via Kernel#load.
#
# TIMEOUTS (guide §6): per-file defaults 120s (file and directory scopes),
# 300s for suite scope; every call site may override with timeout_seconds.
# The timeout discipline follows the retired task-test runner convention:
# TERM the process
# group, wait up to 10s, KILL it if still alive.
require 'open3'
require 'rbconfig'
require_relative 'native_child'

module ScoutCoder
  module TestFileSupport
    FILE_TIMEOUT = 120
    DIRECTORY_TIMEOUT = 120
    SUITE_TIMEOUT = 300
    TERM_GRACE = 10

    # Round-10 step 6: declared, validated bounds for the per-file timeout.
    # MIN: a zero/negative timeout would KILL every child before it could
    # report anything. MAX: the discipline is TERM -> 10s grace -> KILL, so
    # anything beyond an hour is a runaway nobody is watching; 3600s caps
    # the suite-scope default (300s) and any explicit override with headroom.
    MIN_TIMEOUT = 1
    MAX_TIMEOUT = 3600

    # Validate a caller-supplied timeout_seconds against the declared
    # bounds; returns the Integer or raises ParameterException.
    def self.normalize_timeout(value, what = 'timeout_seconds')
      return FILE_TIMEOUT if value.nil?
      n = begin
        Integer(value).tap { |integer| raise ArgumentError if value.is_a?(Numeric) && value != integer }
      rescue ArgumentError, TypeError
        nil
      end
      if n.nil?
        raise ParameterException, "#{what} must be an integer (#{MIN_TIMEOUT}..#{MAX_TIMEOUT}): #{value.inspect}"
      end
      unless (MIN_TIMEOUT..MAX_TIMEOUT).cover?(n)
        raise ParameterException, "#{what} must be between #{MIN_TIMEOUT} and #{MAX_TIMEOUT} seconds: #{n}"
      end
      n
    end

    SUMMARY_RE = /(\d+)\s+tests?,\s*(\d+)\s+assertions?,\s*(\d+)\s+failures?,\s*(\d+)\s+errors?/

    class << self
      # Run ONE test file in a fresh child process. `file` is an absolute
      # path inside the current checkout. Returns a result hash with the
      # per-file receipt classes. `ran` means a test summary was observed;
      # `passed` means a nonempty suite succeeded. Empty discovery, loader
      # failure, other execution failure, signal and timeout stay distinct.
      def run_file(file, timeout_seconds: FILE_TIMEOUT)
        timeout_seconds = normalize_timeout(timeout_seconds)
        agent = Thread.current[:scoutcoder_run_agent]

        if file.to_s.end_with?('.py')
          return run_python_file(file, timeout_seconds: timeout_seconds.to_i, agent: agent)
        end

        out, err, status, timed_out, checkout, load_stage, phase = run_child(file, timeout_seconds: timeout_seconds.to_i, agent: agent)
        summary = out.to_s.lines.reverse.lazy.map(&:strip).detect { |l| l =~ SUMMARY_RE }
        counts = summary && SUMMARY_RE.match(summary)
        tests = counts ? counts[1].to_i : 0
        klass = if timed_out
                  'timeout'
                elsif status.nil?
                  'execution_error'
                elsif status.signaled?
                  'signaled'
                elsif load_stage != 'workflow_loaded'
                  'load_error'
                elsif summary && tests.positive?
                  status.success? && counts[3].to_i.zero? && counts[4].to_i.zero? ? 'clean_pass' : 'assertion_failure'
                elsif status.success? && phase == 'artifact_returned'
                  'no_tests'
                else
                  'execution_error'
                end

        tests = 0 unless %w[clean_pass assertion_failure].include?(klass)
        {'file' => file,
         'workflow_loaded' => checkout.to_s,
         'workflow_load_status' => load_stage,
         'artifact_load_status' => phase,
         'execution_environment' => 'trusted_native_child',
         'signal' => status&.termsig,
         'exit_class' => klass,
         'exit_status' => status ? status.exitstatus : nil,
         'passed' => klass == 'clean_pass',
         'ran' => %w[clean_pass assertion_failure].include?(klass),
         'ok' => %w[clean_pass assertion_failure].include?(klass),
         'timed_out' => klass == 'timeout',
         'tests' => tests,
         'assertions' => counts && counts[2].to_i,
         'failures' => counts && counts[3].to_i,
         'errors' => counts && counts[4].to_i,
         'summary' => summary,
         'stdout' => out,
         'stderr' => err}
      rescue SystemCallError, IOError => error
        {'file' => file.to_s, 'workflow_load_status' => 'not_started',
         'execution_environment' => 'trusted_native_child',
         'exit_class' => 'execution_error', 'exit_status' => nil,
         'passed' => false, 'ran' => false, 'ok' => false, 'timed_out' => false,
         'tests' => 0, 'summary' => nil, 'stdout' => '',
         'stderr' => NativeChild.concise_error("#{error.class}: #{error.message}")}
      end

      # Run EVERY test file under an absolute directory (recursive). Empty
      # discovery is a ParameterException, matching the empty-path
      # semantics of run_for_agent.
      def run(root, timeout_seconds: DIRECTORY_TIMEOUT, files: nil)
        root = File.expand_path(root)
        raise ParameterException, "run: not a directory: #{root}" unless File.directory?(root)

        files ||= discover(root)
        raise ParameterException, "run: no test files found under #{root}" if files.empty?

        files.collect { |f| run_file(f, timeout_seconds: timeout_seconds) }
      end

      # Discover test files under one absolute root: `**/*.rb`, recursive,
      # sorted. Both spellings are kept: project side is conventionally
      # `test_`-prefixed, tmp (share) side is conventionally unprefixed.
      # Round 11 (python tier): `.py` files are discovered alongside `.rb`
      # so directory and suite scopes include the Python tier; each file is
      # dispatched by extension in run_file.
      def discover(root)
        root = File.expand_path(root)
        raise ParameterException, "discover: not a directory: #{root}" unless File.directory?(root)

        (Dir.glob(File.join(root, '**', '*.rb')) +
         Dir.glob(File.join(root, '**', '*.py'))).sort
      end

      # ---------------------------------------------------- python runner

      PYTHON = ENV.fetch('PYTHON', 'python3').freeze
      # unittest summary lines: "Ran N tests" + the verdict tail.
      PYTHON_SUMMARY_RE = /\bRan\s+(\d+)\s+tests?/.freeze
      PYTHON_VERDICT_RE = /\A\s*(OK|FAILED|NO TESTS RAN)/.freeze

      # Run ONE Python unittest file in a fresh child process, mirroring
      # run_child's process discipline (pgroup, TERM -> grace -> KILL,
      # bounded timeout) and run_file's honest-result contract.
      #
      # Runner choice (round-11 b1 probes, tmp/path_kinds/round11/pytest/):
      # the gem provides NO Python test runner (scout-rig's python/ ships
      # only the scout package; ScoutPython offers task/metadata runners,
      # not unittest discovery), so the STANDARD library runner serves:
      # `python3 -m unittest <module>` — the ONLY invocation whose exit
      # codes are meaningful (0 pass, 1 failures/errors, 5 no tests ran).
      # `unittest discover` ignores -p patterns with embedded quotes
      # (probe b1b) and its discovery root semantics need a module
      # package; per-module invocation needs none of that.
      #
      # PYTHONPATH is seeded from ScoutPython.paths (the live scout-rig
      # package, python/ dir of the gem — same source the python_task kind
      # uses; never the dead ~/git/scout-rig checkout hardcode).
      # PYTHONDONTWRITEBYTECODE keeps __pycache__ out of the test tree
      # (asserted by the probes/tests).
      def run_python_file(file, timeout_seconds:, agent: nil)
        file = file.to_s
        checkout = python_checkout_for(file, agent)
        module_name = File.basename(file, '.py')

        env = {
          'PYTHONDONTWRITEBYTECODE' => '1',
          'PYTHONPATH' => python_paths.join(File::PATH_SEPARATOR)
        }
        argv = [PYTHON, '-m', 'unittest', module_name]

        out, err, status, timed_out = NativeChild.run(*argv, env: env, chdir: File.dirname(file),
                                                      timeout_seconds: timeout_seconds)

        combined = out.to_s + "\n" + err.to_s
        summary = combined.lines.reverse.lazy.map(&:strip).detect { |l| l =~ PYTHON_SUMMARY_RE }
        tests = summary ? PYTHON_SUMMARY_RE.match(summary)[1].to_i : 0
        verdict = combined.lines.map(&:strip).detect { |l| l =~ PYTHON_VERDICT_RE }
        verdict &&= verdict.strip

        klass = if timed_out
                  'timeout'
                elsif status.nil?
                  'execution_error'
                elsif status.signaled?
                  'signaled'
                elsif !summary || combined.include?('Failed to import test module:')
                  'load_error'
                elsif tests.zero?
                  'no_tests'
                else
                  status.success? ? 'clean_pass' : 'assertion_failure'
                end

        tests = 0 unless %w[clean_pass assertion_failure].include?(klass)

        {'file' => file,
         'workflow_loaded' => checkout.to_s,
         'workflow_load_status' => 'not_applicable_python',
         'execution_environment' => 'trusted_native_child',
         'signal' => status&.termsig,
         'exit_class' => klass,
         'exit_status' => status ? status.exitstatus : nil,
         'passed' => klass == 'clean_pass',
         'ran' => %w[clean_pass assertion_failure].include?(klass),
         'ok' => %w[clean_pass assertion_failure].include?(klass),
         'timed_out' => klass == 'timeout',
         'tests' => tests,
         'summary' => summary,
         'verdict' => verdict,
         'runner' => argv.join(' '),
         'stdout' => out,
         'stderr' => err}
      end

      # PYTHONPATH entries for the child: the live scout-rig python dirs
      # (ScoutPython.paths is seeded from Scout.python.find_all at load).
      def python_paths
        ScoutPython.paths.compact
      rescue StandardError
        begin
          Scout.python.find_all.compact
        rescue StandardError
          []
        end
      end

      # The workflow checkout owning a Python test: same anchor contract as
      # run_child's ScoutCoder.child_checkout (python/test lives inside the
      # checkout, so the parent directory walk finds workflow.rb).
      def python_checkout_for(file, agent)
        return File.dirname(file) if File.exist?(File.join(File.dirname(file), 'workflow.rb'))
        candidate = File.expand_path('..', File.expand_path(file))
        until candidate == '/' || candidate.nil?
          return candidate if File.exist?(File.join(candidate, 'workflow.rb'))
          candidate = File.dirname(candidate)
        end
        File.dirname(file)
      end

      # Entry for the path_run surfaces: resolves the target through the
      # agent's test_file kind, then dispatches on scope.
      #
      #   scope=file      -> target must exist and be a file (DEFAULT when
      #                      scope is omitted — round-10 step 6 made scope
      #                      optional; the schema no longer marks it required)
      #   scope=directory -> target is the prefix root; every discovered
      #                      test file under it runs
      #   scope=suite     -> BOTH location roots (path is the root selector,
      #                      usually ".")
      #
      # timeout_seconds is validated against MIN_TIMEOUT..MAX_TIMEOUT
      # (1..3600) by normalize_timeout; out-of-range values raise
      # ParameterException before any child process spawns.
      #
      # Empty discovery is a ParameterException (guide: no silent no-op).
      def run_for_agent(agent, target, args)
        scope = args['scope'] || 'file'
        timeout = normalize_timeout(args['timeout_seconds'] || (scope == 'suite' ? SUITE_TIMEOUT : FILE_TIMEOUT))
        # Carry the agent (engine kind registration) into run_file so the
        # child-checkout anchor can consult the pinned kind roots (foreign
        # incorporation regime). Thread-local because run_file's signature
        # is part of the task surface; cleared on exit.
        saved = Thread.current[:scoutcoder_run_agent]
        Thread.current[:scoutcoder_run_agent] = agent
        begin
          run_for_agent_with_agent(agent, target, scope, timeout, args)
        ensure
          Thread.current[:scoutcoder_run_agent] = saved
        end
      end

      def run_for_agent_with_agent(agent, target, scope, timeout, args)

        case scope
        when 'file'
          unless File.file?(target.to_s)
            message = "path_run: test_file at '#{target}' does not exist or is not a file"
            hint = alternate_location_hint(agent, target, args)
            raise ParameterException, [message, hint].compact.join('. ')
          end
          wrap_result(scope, [run_file(target.to_s, timeout_seconds: timeout || FILE_TIMEOUT)], target)
        when 'directory'
          unless File.directory?(target.to_s)
            raise ParameterException, "path_run: '#{target}' is not a directory"
          end
          if agent
            kind, _roots, location = registered_selection(agent, target, args, root_only: false)
            files = discover_location(target.to_s, location)
            authorize_selection!(agent, kind, location, _roots.fetch(location), files)
          else
            files = discover(target.to_s)
          end
          raise ParameterException, "path_run: no test files found under #{target}" if files.empty?
          wrap_result(scope, files.collect { |f| run_file(f, timeout_seconds: timeout || DIRECTORY_TIMEOUT) }, target)
        when 'suite'
          # A suite is the selected registration's declared roots, not
          # the siblings of the selected physical path. This holds for
          # tmp/project/python selectors, missing draft roots and copies.
          kind, roots, _location = registered_selection(agent, target, args, root_only: true)
          files = roots.flat_map do |location, root|
            next [] unless File.directory?(root)
            agent.path_authorize!(kind, root, location, mode: :read)
            selected = discover_location(root, location)
            authorize_selection!(agent, kind, location, root, selected)
            selected
          end.sort.uniq
          raise ParameterException, 'path_run: no test files found for suite scope' if files.empty?

          wrap_result(scope, files.collect { |f| run_file(f, timeout_seconds: timeout || SUITE_TIMEOUT) }, target)
        else
          raise ParameterException, "path_run: unknown scope #{scope.inspect} (file, directory or suite)"
        end
      end

      private

      # The current custom-operation adapter may strip kind/location. In
      # that case use the already resolved, authorized target to identify
      # one registered test kind. Never guess a sibling checkout; an
      # ambiguous registration needs the engine to preserve its identity.
      def registered_selection(agent, target, args, root_only:)
        unless agent && agent.respond_to?(:path_kind_registry)
          raise ParameterException, 'path_run: suite/directory selection requires a registered test kind'
        end
        kinds = args['kind'] ? [args['kind']] : agent.path_kind_registry.keys
        absolute = File.expand_path(target.to_s)
        matches = kinds.filter_map do |kind|
          definition = agent.path_kind_definition(kind)
          next unless definition.dig('operations', 'path_run') && definition.fetch('locations', []).include?('project')
          roots = definition.fetch('locations').to_h do |location|
            root = definition.fetch('roots').fetch(location)
            # Roots are pinned by the engine; Path values may require
            # resolving the current mapping before comparison.
            root = Path.setup(root.to_s).find(:current) unless root.to_s.start_with?('/')
            [location, File.expand_path(root.to_s)]
          end
          selected = roots.select do |location, root|
            next false if args['location'] && args['location'].to_s != location
            if root_only
              # Generic (hookless) kind copies may resolve '.' to
              # '<root>/.rb'. Match only that exact selector spelling.
              absolute == root || absolute == File.join(root, '.rb')
            else
              absolute == root || absolute.start_with?(root + File::SEPARATOR)
            end
          end
          next if selected.empty?
          if selected.length > 1
            raise ParameterException, 'path_run: target matches multiple locations; specify location explicitly'
          end
          [kind, roots, selected.keys.first]
        end
        if matches.length != 1
          raise ParameterException, "path_run: expected one registered test kind for #{target}, found #{matches.length}; cannot infer suite/directory scope"
        end
        matches.first
      end

      def discover_location(root, location)
        pattern = case location
                  when 'tmp' then '**/*.rb'
                  when 'project' then '**/test_*.rb'
                  when 'python' then 'test_*.py'
                  else raise ParameterException, "path_run: unknown test location #{location.inspect}"
                  end
        Dir.glob(File.join(root, pattern)).select { |file| File.file?(file) }.sort
      end

      def authorize_selection!(agent, kind, location, root, files)
        files.each do |file|
          ScoutCoder.path_kind_assert_test_file_containment!(file, root, file, location)
          agent.path_authorize!(kind, file, location, mode: :read)
        end
      end

      # Report only exact, readable counterparts of a missing file. The engine
      # may remove the kind from custom-operation arguments. Confirm the target
      # belongs to the production mapping before suggesting a test_file call.
      def alternate_location_hint(agent, target, args)
        path = args['path']
        return unless path && agent.respond_to?(:path_kind_definition)

        kind = args['kind'] || 'test_file'
        definition = agent.path_kind_definition(kind)
        return unless definition.is_a?(Hash)

        location = args['location'] || definition.fetch('default_location')
        resolve = lambda do |loc|
          if args['path_map']
            agent.resolve_path(kind, path, loc, args['path_map'])
          else
            agent.resolve_path(kind, path, loc)
          end
        end
        return unless resolve.call(location).to_s == target.to_s

        matches = definition.fetch('locations').select do |other|
          next false if other == location

          candidate = resolve.call(other)
          agent.path_authorize!(kind, candidate, other, mode: :read)
          File.file?(candidate.to_s)
        rescue ParameterException, SecurityError, SystemCallError
          false
        end
        return if matches.empty?

        "Found #{path.inspect} for kind=#{kind.inspect} at " \
          "#{matches.map { |loc| "location=#{loc.inspect}" }.join(' or ')}. " \
          "Retry path_run with the intended location. No test ran"
      rescue ParameterException, KeyError, SecurityError, SystemCallError
        nil
      end

      # Aggregate one per-file result list into the path_run return shape.
      def wrap_result(scope, results, target)
        passed = results.count { |r| r['passed'] }
        failed = results.count { |r| !r['passed'] && r['ran'] }
        not_run = results.count { |r| !r['ran'] }
        {'scope' => scope,
         'target' => target.to_s,
         'count' => results.length,
         'passed' => passed,
         'failed' => failed,
         'not_run' => not_run,
         'ok' => failed.zero? && not_run.zero? && passed == results.length,
         'results' => results}
      end

      # Fresh child process with the repo-conventional loader and the
      # TERM -> KILL timeout discipline. `pgroup: true`
      # makes the child its own process-group leader so the negative-pid
      # signal reaches the whole tree.
      def run_child(file, timeout_seconds:, agent: nil)
        # Anchor contract (see ScoutCoder.child_checkout): the child loads
        # the workflow.rb of the project checkout that OWNS this test file.
        # `file` is the resolved absolute target; `agent` (when present,
        # supplied via run_for_agent) carries the engine-registered kind
        # roots, so the pinned-root fallback can identify a foreign project
        # that registered the kinds itself. The respond_to? guard keeps
        # direct TestFileSupport.run_file callers (no agent) working.
        pinned = agent.respond_to?(:path_kind_definition) ?
                   (agent.path_kind_definition('test_file') rescue nil) : nil
        pinned_root = pinned.is_a?(Hash) && pinned['roots'].is_a?(Hash) ?
                        pinned['roots']['tmp'] : nil
        checkout = if ScoutCoder.respond_to?(:child_checkout)
                     ScoutCoder.child_checkout(file: file, pinned_root: pinned_root)
                   else
                     ScoutCoder::PATH_KIND_ROOT
                   end

        out, err, status, timed_out, load_stage, phase = NativeChild.run_workflow_file(
          file, checkout: checkout, timeout_seconds: timeout_seconds, test_file: true)
        [out, err, status, timed_out, checkout, load_stage, phase]
      end
    end
  end
end
