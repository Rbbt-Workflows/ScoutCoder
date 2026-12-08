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
        "Scout entity module files for #{target_workflow_name}. Drafts live in share/entities and are " \
        "loaded automatically by the OWNING workflow's LiveWorkflow share load (authoring surface). " \
        "Promoted copies live in lib/#{target_workflow_name}/entity/<entity>.rb — a DISTINCT purpose: " \
        'a promoted file is NOT loaded automatically. After promotion the next required action is to ' \
        "include it in the OWNING workflow's loader using that workflow's established wiring " \
        "convention (ScoutCoder's own workflow.rb explicit require_relative lines are the in-repo " \
        'example). When promoting related definitions: defer intermediate reloads (defer_reload on ' \
        'each promote), make the entity available before any dependent property, wire the loader ' \
        'explicitly, then reload exactly once. promotion_status: succeeded means the move AND the ' \
        'reload succeeded in the promoting process — it is NOT a fresh-process or ' \
        'downstream-consumer guarantee: a downstream consumer must resolve and execute after reload ' \
        'in its own runtime. Verification levels differ: path_validate is static analysis (no ' \
        'execution); path_smoke checks construction, registration and accessors in a fresh child (no ' \
        'property-result execution); path_run executes in a fresh child process under caller ' \
        'authority; the native debug_task may replay persisted jobs (clean: true recomputes but is ' \
        'not a fresh OS process). Reload is root-scoped, process-local cache invalidation — no ' \
        'cross-process propagation, no distributed invalidator, no global Step updates. ' \
        'Virtual paths are relative to the kind root: an entity name such as DemoWidget or AGS::Gene ' \
        "(CamelCase is canonical; legacy snake_case such as demo_widget is accepted with a " \
        "warning), no .rb suffix and no physical prefix (share/entities/, lib/#{target_workflow_name}/entity/); " \
        'the file declares the matching module, using nested or qualified Ruby syntax.',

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

        out, err, status = Open3.capture3(RbConfig.ruby, '-e', script,
                                          chdir: root_dir)
        if status.success?
          {'ok' => true, 'kind' => 'entity', 'op' => 'smoke',
           'path' => path, 'location' => location, 'module' => module_name,
           'stage' => 'register', 'dispatched' => false,
           'exit_status' => status.exitstatus,
           'stdout' => out, 'stderr' => err}
        else
          detail = (out + err).lines.collect(&:strip).reject(&:empty?).last.to_s[0, 300]
          raise ParameterException,
                "smoke: entity '#{path}' (module #{module_name}) failed (exit #{status.exitstatus}): #{detail}"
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
