require File.expand_path(__FILE__).sub(%r(/test/.*), '/test/test_helper.rb')

require 'fileutils'
require 'json'
require 'tmpdir'

# ---------------------------------------------------------------------------
# Round: path-kind contract fixes 2 / 4 / 6 (in-checkout description and
# validation-surface changes; NO tier-mapping spelling changes).
#
#   fix 4 — `module ::Gene` must VALIDATE for the `entity` kind (and the
#           property module-match for `entity_property`): the session
#           evidence (main.chat#44-48) showed the old detector rejecting a
#           legal Ruby top-level spelling with a misleading "found none".
#   fix 2 — every path-tool-facing kind description carries one compact
#           virtual-path GRAMMAR statement (relative to the kind root, no
#           .rb suffix, no physical prefix; nested for entity_property;
#           "." root selector only for enumeration on test_file).
#   fix 6 — the test_file kind description surfaces the tier PAIRING MAP
#           (tmp -> project spellings for task / entity / entity_property /
#           integration, including the tmp-side entity_property asymmetry
#           <entity>/<entity>.<property>.rb, NOT <entity>/<property>.rb).
#
# These tests are grep-style description assertions on distinctive
# substrings (robust to minor rewording) plus behavior checks through the
# validate path. Description assertions run against the PATH_KINDS
# constants AS LOADED for this process (the same objects the engine copies
# at registration), and against the registered agent surface after
# integrate_workflow_path_kinds for the test_file pairing map.
# ---------------------------------------------------------------------------
class TestPathKindContractFixes < Test::Unit::TestCase
  def setup
    @sandbox = Dir.mktmpdir('r-fix246')
    @saved_cwd = Dir.pwd
    @agent = LLM::Agent.new
    @agent.integrate_workflow_path_kinds(ScoutCoder)
  end

  def teardown
    Dir.chdir(@saved_cwd) if @saved_cwd && Dir.pwd != @saved_cwd
    FileUtils.rm_rf(@sandbox) if @sandbox
  end

  # ---------------------------------------------------------------- helpers

  # The entity / entity_property validate lambdas hardcode their kind name
  # (agent.resolve_path('entity', ...)), so the sandbox copy must be
  # registered under the REAL name for the handler to resolve into the
  # sandbox roots. This agent is per-test (created in setup) and the
  # PATH_KINDS constant itself is not mutated — only this agent's registry
  # entry is repointed, so no cross-test leakage.
  def sandbox_kind!(kind)
    base = @agent.path_kind_definition(kind)
    copy = {}
    base.each { |k, v| copy[k] = v }
    copy['roots'] = {
      'tmp' => Path.setup(File.join(@sandbox, 'share', KIND_SUBDIR[kind])),
      'project' => Path.setup(File.join(@sandbox, 'lib', 'ScoutCoder'))
    }
    @agent.register_path_kind(kind, copy)
    kind
  end

  KIND_SUBDIR = {
    'entity' => 'entities', 'entity_property' => 'entity_properties',
    'task' => 'tasks', 'test_file' => 'test'
  }.freeze

  def write_draft(kind, path, content)
    root = @agent.path_kind_definition(kind)['roots']['tmp']
    full = File.join(root, "#{path}.rb")
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
    full
  end

  def kind_root(kind)
    @agent.path_kind_definition(kind)['roots']['tmp'].to_s
  end

  # Drive the engine's validate the same way the regression suite does:
  # through the installed tool (path_validate), which routes through the
  # agent's operation table and the sandboxed-kind root pins.
  def validate_result(kind, path)
    h = { 'kind' => kind, 'path' => path, 'location' => 'tmp' }
    @agent.other_options[:tools]['path_validate'].first.call('path_validate', h)
  end

  def entity_fixture!(kind, entity, property: nil, module_prefix: '')
    content =
      if property
        "module #{module_prefix}#{ScoutCoder.path_kind_entity_module_name(entity)}\n" \
          "  property :#{property} => :single do\n    'x'\n  end\nend\n"
      else
        "module #{module_prefix}#{ScoutCoder.path_kind_entity_module_name(entity)}\n" \
          "  extend Entity\nend\n"
      end
    virtual = property ? "#{entity}/#{property}" : entity
    write_draft(kind, virtual, content)
  end


  # ------------------------------------------------------------ fix 4 tests

  def test_entity_validate_accepts_module_colon_colon_spelling
    Dir.chdir(@sandbox)
    sandbox_kind!('entity')
    write_draft('entity', 'gene', "module ::Gene\n  extend Entity\nend\n")
    r = validate_result('entity', 'gene')
    assert_equal true, r['ok'], "module ::Gene must validate: #{r['reasons'].inspect}"
    assert_equal 'Gene', r['module'], 'bare name must be captured despite the leading ::'

    write_draft('entity', 'demo_widget', "module DemoWidget\n  extend Entity\nend\n")
    r = validate_result('entity', 'demo_widget')
    assert_equal true, r['ok'], "module Gene spelling must still validate: #{r['reasons'].inspect}"
  end

  def test_entity_property_validate_module_match_accepts_leading_colons
    Dir.chdir(@sandbox)
    sandbox_kind!('entity')
    sandbox_kind!('entity_property')
    write_draft('entity', 'gene', "module ::Gene\n  extend Entity\nend\n")
    write_draft('entity_property', 'gene/entrez', "module ::Gene\n  property :entrez => :single do\n    'x'\n  end\nend\n")
    r = validate_result('entity_property', 'gene/entrez')
    assert_equal true, r['ok'], "property file under module ::Gene must validate: #{r['reasons'].inspect}"
    assert_equal 'Gene', r['module']
  end

  def test_entity_validate_still_rejects_mismatched_module_name
    Dir.chdir(@sandbox)
    sandbox_kind!('entity')
    write_draft('entity', 'other_thing', "module ::Gene\n  extend Entity\nend\n")
    r = validate_result('entity', 'other_thing')
    assert_equal false, r['ok']
    assert_match(/module must be `OtherThing`/, r['reasons'].join(' '))
  end

  # ------------------------------------------------------------ fix 2 tests

  def test_all_kind_descriptions_carry_the_grammar_sentence
    ScoutCoder::PATH_KINDS.each do |name, defn|
      desc = defn['description'].to_s
      assert_include desc, 'Virtual paths are relative to the kind root',
                     "#{name} description must state the grammar anchor"
      assert_include desc, '.rb suffix',
                     "#{name} description must warn against the .rb suffix"
    end
  end

  def test_entity_property_description_states_nested_shape
    assert_include ScoutCoder::PATH_KINDS['entity_property']['description'],
                   'NESTED'
    assert_include ScoutCoder::PATH_KINDS['entity_property']['description'],
                   '<entity>/<property>'
  end

  # (round-14 path_run consolidation: the retired test-runner task is gone; the
  # union description now carries the grammar for the shared tool.)
  def test_path_run_task_desc_carries_grammar
    desc = ScoutCoder.path_kind_test_file_definition['operations']['path_run']['description'].to_s
    assert_include desc, 'tier-prefixed'
    assert_include desc, 'no .rb suffix'
    assert_include desc, 'project checkout that owns the test file'
  end

  def test_path_run_custom_op_description_carries_grammar_and_anchor
    d = ScoutCoder.path_kind_test_file_definition['operations']['path_run']['description'].to_s
    assert_include d, 'tier-prefixed'
    assert_include d, 'no .rb suffix'
    assert_include d, 'project checkout that owns the test file'
    # union contract facts (round-14 decision-record)
    assert_include d, 'kind=probe'
    assert_equal false, d.include?('default file'), 'no declared defaults in the union schema' # round-14: refute_include unavailable here
    props = ScoutCoder.path_kind_test_file_definition['operations']['path_run']['parameters']['properties']
    assert_equal %w[scope source timeout_seconds], props.keys.sort
    refute props.values.any? { |v| v.key?('default') }, 'union schema declares no defaults'
  end

  # ------------------------------------------------------------ fix 6 tests

  def test_test_file_description_carries_the_pairing_map
    d = ScoutCoder::PATH_KINDS['test_file']['description'].to_s
    assert_include d, 'Paired-test tiers'
    assert_include d, 'share/test/task/<name>.rb'
    assert_include d, 'test/ScoutCoder/tasks/test_<name>.rb'
    # CamelCase convention (decision artifact): the entity tier is spelled
    # <Type> (own spelling — CamelCase canonical, legacy snake keeps its
    # snake), and the pairing map stays parsing-free (D2).
    assert_include d, 'share/test/entity/<Type>.rb'
    assert_include d, 'test/ScoutCoder/entity/test_<Type>.rb'
    assert_include d, 'share/test/entity_property/<Type>/<Type>.<property>.rb'
    assert_include d, 'test/ScoutCoder/entity/<Type>/test_<property>.rb'
    assert_include d, 'share/test/integration/<name>.rb'
    assert_include d, 'test/ScoutCoder/integration/test_<name>.rb'
    # The tmp-side asymmetry is called out explicitly.
    assert_include d, 'NOT <Type>/<property>.rb'
    # The convention note names both spellings.
    assert_include d, 'CamelCase is canonical'
    assert_include d, 'legacy snake_case keeps its snake spelling'
  end

  def test_pairing_map_sentences_match_the_mapping_authority_spellings
    # The description echoes the SAME spellings path_kind_map_forward
    # produces; pin the distinctive ones so the echo cannot drift away
    # from the authority without failing here.
    d = ScoutCoder::PATH_KINDS['test_file']['description'].to_s
    fwd = ScoutCoder.path_kind_map_forward_segments(['task', 'greet_user'], 'tmp')
    assert_equal 'task/greet_user.rb', fwd, 'authority check (tmp task tier)'
    assert_include d, 'task -> share/test/task/<name>.rb -> test/ScoutCoder/tasks/test_<name>.rb'
    fwd = ScoutCoder.path_kind_map_forward_segments(['entity_property', 'demo_widget', 'tag_palette'], 'tmp')
    assert_equal 'entity_property/demo_widget/demo_widget.tag_palette.rb', fwd,
                 'authority check (tmp entity_property tier uses the doubled filename)'
  end

  # ------------------------------------------- B1: alias resolution
  # (v3 consolidation) Path normalization is owned by the generic Scout-AI  # (v3 consolidation) Path normalization is owned by the generic Scout-AI
  # Path Engine and the fix IS installed in this environment: a single
  # trailing declared extension is accepted as an alias of the canonical
  # extensionless virtual path (the SAME resource and receipt identity),
  # and a doubled extension is rejected with a bounded diagnostic that
  # names the canonical spelling (engine path_canonical). The v3 evidence
  # (06 log lines 487-488 and 570-582: the double-.rb path_write and the
  # failed path_rename) was this engine defect, not a kind defect. These
  # tests pin the corrected behaviour through the engine surface on a
  # sandboxed kind, so a per-kind suffix workaround can never be
  # re-justified by a local regression.
  def test_single_trailing_declared_extension_resolves_as_alias
    Dir.chdir(@sandbox)
    sandbox_kind!('entity')
    write_draft('entity', 'gene', "module Gene\n  extend Entity\nend\n")
    canonical = @agent.resolve_path('entity', 'gene', 'tmp').to_s
    aliased = @agent.resolve_path('entity', 'gene.rb', 'tmp').to_s
    assert_equal canonical, aliased,
                 'a single trailing declared extension must resolve to the canonical resource'
    assert File.file?(canonical), 'the canonical physical file must exist'
  end

  def test_doubled_extension_is_rejected_naming_the_canonical_path
    Dir.chdir(@sandbox)
    sandbox_kind!('entity')
    write_draft('entity', 'gene', "module Gene\n  extend Entity\nend\n")
    error = assert_raise(ParameterException) do
      @agent.resolve_path('entity', 'gene.rb.rb', 'tmp')
    end
    assert_include error.message, 'repeats the .rb extension'
    assert_include error.message, '"gene"',
                   'the diagnostic must name the canonical virtual path'
  end

  def test_rename_accepts_the_single_suffixed_alias
    # v3 field failure (06 log lines 570-582): rename addressed through the
    # suffixed spelling failed with a source-not-found error under the old
    # engine. With the installed engine fix the alias resolves and the
    # rename succeeds with no per-kind workaround.
    Dir.chdir(@sandbox)
    sandbox_kind!('entity')
    write_draft('entity', 'gene', "module Gene\n  extend Entity\nend\n")
    h = { 'kind' => 'entity', 'path' => 'gene.rb',
          'name' => 'gene_renamed.rb' }
    @agent.other_options[:tools]['path_rename'].first.call('path_rename', h)
    assert File.file?(File.join(kind_root('entity'), 'gene_renamed.rb')),
           'rename via the suffixed alias must succeed'
    refute File.file?(File.join(kind_root('entity'), 'gene.rb.rb')),
           'no malformed double-suffixed artifact may be created'
  end
end
