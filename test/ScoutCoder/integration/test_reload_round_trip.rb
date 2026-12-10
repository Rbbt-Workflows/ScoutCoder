require 'test/unit'
require 'fileutils'
require 'json'
require 'tmpdir'
require File.expand_path('../../test_helper.rb', __dir__)

# Step 5 (reload build): the consumer round trip on a disposable fixture
# workflow under tmp/, exercising BOTH acceptance scenarios in one flow:
#
#   1. PROMOTE TRIGGER: load fixture -> promote a draft from its share/ to
#      its lib/ through the REAL promote operation (agent tool surface,
#      sandboxed copy of the production task kind, same pattern as
#      test_workflow_reload.rb) -> the promotion_post_move hook fires the
#      full reload: stale share-path feature purged, promoted lib/ version
#      in effect behaviorally.
#   2. EXPLICIT TRIGGER: edit a lib/ file of the same fixture -> invoke the
#      ScoutCoder `reload_workflow` task with the fixture root -> new
#      content in effect behaviorally.
class TestReloadIntegrationRoundTrip < Test::Unit::TestCase
  ROOT = File.expand_path('../../..', __dir__)

  def setup
    @sandbox = Dir.mktmpdir('reload-integration')
    @saved_cwd = Dir.pwd
  end

  def teardown
    Dir.chdir(@saved_cwd) if Dir.pwd != @saved_cwd
    FileUtils.rm_rf(@sandbox)
  end

  def seed_fixture!
    # Minimal checkout: workflow.rb has NO require of its own (so the
    # promote destination does not pre-exist; the lib file is created BY
    # the promote). The share/ draft carries VERSION = :share and the
    # promoted lib version sets :lib.
    FileUtils.mkdir_p(File.join(@sandbox, 'share', 'tasks'))
    FileUtils.mkdir_p(File.join(@sandbox, 'share', 'test'))
    FileUtils.mkdir_p(File.join(@sandbox, 'lib', 'FxWf', 'tasks'))
    File.write(File.join(@sandbox, 'workflow.rb'),
               "module FxWf\n  extend Workflow\nend\n")
    File.write(File.join(@sandbox, 'share', 'tasks', 'versioned.rb'),
               "require 'scout'\n" \
               "module FxWf; VERSION = :share; end\n")
  end

  # Sandboxed copy of the production task kind, roots pinned to the
  # fixture, same shallow-dup pattern as test_workflow_reload.rb (a Proc
  # hook makes Marshal-copy impossible; recorded there).
  def register_hooked_agent
    copy = {}
    ScoutCoder::PATH_KINDS['task'].each { |k, v| copy[k] = v.is_a?(Hash) ? v.dup : v }
    copy['roots'] = {
      'tmp' => Path.setup(File.join(@sandbox, 'share', 'tasks')),
      'project' => Path.setup(File.join(@sandbox, 'lib', 'FxWf', 'tasks'))
    }
    copy['project_root'] = @sandbox
    agent = LLM::Agent.new
    agent.register_path_kind('task', copy)
    agent
  end

  def promote(agent)
    raw = agent.other_options[:tools]['path_promote'].first.call(
      'path_promote', { 'kind' => 'task', 'path' => 'versioned' })
    Hash === raw ? raw : JSON.parse(raw)
  end

  def test_promote_then_lib_edit_round_trip
    seed_fixture!
    Dir.chdir(@sandbox) do
      # Load the fixture: only the share draft exists at first (the lib
      # file is created BY the promote), and it is loaded explicitly,
      # caching the share spelling — the stale state the fix targets.
      wf = Workflow.require_workflow('./workflow.rb', silent: true)
      share_feature = File.join(@sandbox, 'share', 'tasks', 'versioned.rb')
      require share_feature
      assert_equal :share, FxWf::VERSION
      assert wf.equal?(Workflow.require_workflow('./workflow.rb', silent: true))

      # 1. PROMOTE through the real agent surface: hook reloads the fixture.
      agent = register_hooked_agent
      r = promote(agent)
      assert_equal true, r['promoted'], r.inspect
      assert File.file?(File.join(@sandbox, 'lib', 'FxWf', 'tasks', 'versioned.rb'))
      refute File.exist?(share_feature), 'engine moved the draft away'
      refute $LOADED_FEATURES.include?(share_feature),
             'the old share feature must not remain in the loaded-feature registry'

      # The promote result carries the hook's merged report: the reload
      # ran and targeted the fixture checkout.
      assert_equal 'workflow_reload', r['post_move'], r.inspect
      assert_equal true, r['reload']['ok'], r['reload'].inspect
      assert_equal File.realpath(@sandbox), r['reload']['root']

      # Promotion moves the file but does not wire the loader. Do that
      # explicitly, then activate through the public live operation.
      lib_feature = File.join(@sandbox, 'lib', 'FxWf', 'tasks', 'versioned.rb')
      File.write(File.join(@sandbox, 'workflow.rb'),
                 "module FxWf\n  extend Workflow\nend\n" \
                 "require_relative 'lib/FxWf/tasks/versioned'\n")
      activated = LLM.call_workflow(ScoutCoder, :reload_workflow, {'root' => @sandbox})
      raise activated if activated.is_a?(Exception)
      assert_equal true, activated['ok'], activated.inspect
      assert $LOADED_FEATURES.include?(lib_feature),
             'the ordinary owner loader must now include the promoted file'
      refute_nil FxWf::VERSION

      # 2. EXPLICIT TRIGGER: lib edit + reload_workflow task.
      File.write(File.join(@sandbox, 'lib', 'FxWf', 'tasks', 'versioned.rb'),
                 "require 'scout'\n" \
                 "module FxWf\n  VERSION = :edited\n  def self.marker; :edited; end\nend\n")
      refute_equal :edited, FxWf::VERSION, 'editing source must not activate it'
      report = LLM.call_workflow(ScoutCoder, :reload_workflow,
                                 {'root' => @sandbox, 'full_report' => true})
      raise report if report.is_a?(Exception)
      assert_equal true, report['ok'], report.inspect
      assert report['purged'].any? { |p| p.end_with?('lib/FxWf/tasks/versioned.rb') }
      assert_equal :edited, FxWf::VERSION,
                   'edited lib content must be in effect after the explicit reload'
      assert_equal :edited, FxWf.marker
    end
  end
end
