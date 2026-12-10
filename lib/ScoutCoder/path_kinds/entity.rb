# The `entity` path kind (split out of path_kinds.rb in round 9).
# Behavior preserved from the pre-split definition; the aggregator
# lib/ScoutCoder/path_kinds.rb merges this constant into PATH_KINDS.
# See the aggregator header for the engine contract and load order
# (support + test_file load before any kind file).
module ScoutCoder

    # -------------------------------------------------------------------
    # Round 7: `entity` — Scout entity module files, one file per entity.
    #   tmp     -> <checkout>/share/entities                    LiveWorkflow authoring drafts
    #   project -> <checkout>/lib/<workflow>/entity            promoted copies (NOT auto-loaded: the
    #   owning workflow's loader must wire them explicitly — see the kind description)
    # One file per full constant path, e.g. share/entities/AGS::Gene.rb.
    # Entity names are CamelCase (canonical; e.g. DemoWidget); legacy
    # snake_case names (e.g. demo_widget) are accepted with a warning.
    # -------------------------------------------------------------------
  PATH_KIND_ENTITY_DEFINITION = {
      'description' =>
        "Entity modules for #{target_workflow_name}. Virtual paths are relative to the kind root: " \
        'DemoWidget or AGS::Gene; no .rb suffix or physical prefix. CamelCase is canonical; legacy snake_case warns. ' \
        'Drafts in share/entities load through LiveWorkflow; promoted lib definitions need explicit loader wiring. ' \
        'path_smoke explicitly loads the source and checks registration, not consumer access. ' \
        'For a behavioral check use path_run with a probe or test in the owning checkout. ' \
        'Promotion is optional; defer reload for related moves. Reload is process-local; verify the intended consumer separately.',

      'extension' => 'rb',
      'locations' => ['tmp', 'project'],
      'default_location' => 'tmp',

      'roots' => {
        'tmp' => Scout.share.entities,
        'project' => Scout.lib[target_workflow_name].entity
      },

      'sandbox' => true,

      'capabilities' => {
        'read' => true, 'write' => true, 'edit' => true, 'list' => true,
        'move' => true, 'rename' => true, 'delete' => true,
        'validate' => true, 'smoke' => true,
        'promote' => true
      },

      'validate' => lambda do |agent, path, location, args|
        resolve_kind = args['kind'] || 'entity'
        target = agent.resolve_path(resolve_kind, path, location)
        errors, warnings = [], []

        unless File.file?(target.to_s)
          return {'ok' => false, 'kind' => 'entity', 'op' => 'validate',
                  'path' => path, 'location' => location,
                  'reasons' => ["target does not exist or is not a file: #{target}"]}
        end

        content = File.read(target.to_s)

        begin
          RubyVM::AbstractSyntaxTree.parse(content)
        rescue SyntaxError => e
          errors << "ruby syntax error: #{e.message}"
        end

        if errors.empty?
          file_name = File.basename(path.to_s, '.rb')
          expected = ScoutCoder::EntityDefinitionSupport.validate_entity_type_name!(
            file_name, File.dirname(target.to_s), errors, warnings, 'entity name'
          )
          ScoutCoder::EntityDefinitionSupport.validate_entity_body(content, expected, errors, warnings) if expected
        end

        {'ok' => errors.empty?, 'kind' => 'entity', 'op' => 'validate',
         'path' => path, 'location' => location,
         'module' => expected, 'reasons' => errors, 'warnings' => warnings}
      end,

      # -----------------------------------------------------------------
      # smoke (round 9 contract): the entity module loads/resolves AND is
      # registered as an entity (Entity::MODULES). No dispatch of any
      # kind. Verified: this IS the round-5 behavior modulo the failure
      # envelope (registration assertions unchanged, fresh-process load
      # unchanged); the only round-9 change is that every failure is a
      # ParameterException carrying the stage instead of an ok:false
      # payload or an in-child abort message.
      #
      # TRUST BOUNDARY: loads agent-authored Ruby in a fresh child
      # process (Open3.capture3, chdir PATH_KIND_ROOT); no OS sandbox.
      # -----------------------------------------------------------------
      'smoke' => lambda do |agent, path, location, args|
        resolve_kind = args['kind'] || 'entity'
        target = agent.resolve_path(resolve_kind, path, location)
        # Fresh-process CWD: the PROJECT checkout root, so './workflow.rb'
        # resolves in the child even when the kind roots point at a sandbox
        # (tests/probes). Derived from the kind definition, never hardcoded.
        root_dir = agent.path_kind_definition(resolve_kind).fetch('project_root', nil) ||
                   File.expand_path('../../..', agent.path_kind_definition(resolve_kind).fetch('roots').fetch('project').to_s)
        name = File.basename(path.to_s, '.rb')

        unless File.file?(target.to_s)
          raise ParameterException,
                "smoke: entity '#{path}' failed at stage=check: target does not exist or is not a file: #{target}"
        end

        content = File.read(target.to_s)
        begin
          RubyVM::AbstractSyntaxTree.parse(content)
        rescue SyntaxError => e
          raise ParameterException,
                "smoke: entity '#{path}' failed at stage=check: ruby syntax error: #{e.message}"
        end

        module_name = ScoutCoder.path_kind_entity_module_name(name)

        script = <<~RUBY
          require 'scout-ai'
          module_name = #{module_name.inspect}
          draft = #{target.to_s.inspect}
          stage = 'load'
          namespace = module_name.rpartition('::').first
          if !namespace.empty? && !Object.const_defined?(namespace, false) && File.file?('workflow.rb')
            Workflow.require_workflow './workflow.rb'
          end
          load draft
          mod = Object.const_get(module_name, false) rescue nil
          abort("smoke: failed at stage=define: entity module not defined after workflow load: \#{module_name}") if mod.nil?
          stage = 'register'
          unless Entity::MODULES.include?(mod)
            abort("smoke: failed at stage=register: entity module not registered in Entity::MODULES: \#{module_name}")
          end
          puts "SMOKE_OK stage=\#{stage} entity=\#{module_name} dispatched=false"
        RUBY

        out, err, status, timed_out = ScoutCoder::NativeChild.run(RbConfig.ruby, '-e', script, chdir: root_dir)
        if timed_out
          raise ParameterException, "smoke: entity '#{path}' failed at stage=timeout (120 seconds)"
        end
        if status&.success? && out.lines.any? { |line| line.start_with?('SMOKE_OK ') }
          {'ok' => true, 'kind' => 'entity', 'op' => 'smoke',
           'path' => path, 'location' => location, 'module' => module_name,
           'stage' => 'register', 'dispatched' => false,
           'exit_status' => status.exitstatus,
           'execution_environment' => 'trusted_native_child',
           'verification_scope' => 'explicit_source_load',
           'checkout_root' => root_dir.to_s,
           'stdout' => out, 'stderr' => err}
        else
          detail = (out + err).lines.collect(&:strip).reject(&:empty?).last.to_s[0, 300]
          raise ParameterException,
                "smoke: entity '#{path}' (module #{module_name}) failed (exit #{status&.exitstatus}): #{detail}"
        end
      end,

      'promotion_destination' => 'project',

      # (Reload build, step 3) post-move workflow reload (shared hook,
      # ScoutCoder::WorkflowReload::PROMOTION_POST_MOVE): purge +
      # re-evaluate the owning checkout, never a writer.
      'promotion_post_move' => ScoutCoder::WorkflowReload::PROMOTION_POST_MOVE,

      # (Round 10, step 6: the paired-test RELOCATION hook is REMOVED.
      # Test files are first-class `test_file` kind resources that promote
      # themselves through the test_file kind's own promote path; the Path
      # engine promotes one resource at a time and ScoutCoder coordinates
      # related promotions. A source-kind promotion therefore moves ONLY
      # the source file.)
  }.freeze
end
