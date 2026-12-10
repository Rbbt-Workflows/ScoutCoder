require 'test/unit'
require 'fileutils'
require 'json'
require 'tmpdir'
require 'timeout'
require File.expand_path('../../test_helper.rb', __dir__)

# Step 4 (reload build): the explicit reload surface — the ScoutCoder
# `reload_workflow` task. Covers (a) fixture lib/ edit + task invocation
# reloads behaviorally, (b) the task is registered on the workflow
# (run_task-callable surface), (c) default root = the ScoutCoder checkout
# with @@target_workflow identity preserved, (d) bad root surfaces
# ParameterException, not a swallowed error.
#
# The default-root case reloads the REAL ScoutCoder checkout inside the
# test process (same discipline as test_workflow_reload.rb step-3 case:
# identical module object, memo untouched, job runs in-process).
class TestReloadWorkflowTask < Test::Unit::TestCase
  ROOT = File.expand_path('../../..', __dir__)

  def setup
    @sandbox = Dir.mktmpdir('reload-task')
  end

  def teardown
    FileUtils.rm_rf(@sandbox)
  end

  # Fixture workflow: workflow.rb requires lib file with a sentinel
  # version constant; the task's reload must pick up an edit to it.
  def seed_fixture!(dir, version = 1)
    FileUtils.mkdir_p(File.join(dir, 'lib', 'FxWf'))
    FileUtils.mkdir_p(File.join(dir, 'share'))
    File.write(File.join(dir, 'lib', 'FxWf', 'sentinel.rb'),
               "module FxWf; VERSION = #{version}; end\n")
    File.write(File.join(dir, 'workflow.rb'),
               "require_relative 'lib/FxWf/sentinel'\n" \
               "module FxWf\n  extend Workflow\nend\n")
  end

  # Exercise the actual live-export dispatch, without cleaning persisted jobs.
  def run_task(root = nil, full_report: false)
    args = {}
    args['root'] = root if root
    args['full_report'] = full_report if full_report
    result = LLM.call_workflow(ScoutCoder, :reload_workflow, args)
    raise result if result.is_a?(Exception)
    result
  end

  # (b) + (a): registered surface, then behavioral edit-reload.
  def test_fixture_lib_edit_then_task_reload_new_content_in_effect
    seed_fixture!(@sandbox, 1)
    wf = Workflow.require_workflow(File.join(@sandbox, 'workflow.rb'), silent: true)
    assert_equal 1, FxWf::VERSION

    # (b) task-registry assertion, sibling style (job construction works):
    # the task lives on the ScoutCoder workflow (the surface run_task uses),
    # so construct its job there; it is invoked with the fixture root.
    job = ScoutCoder.job(:reload_workflow, nil, 'root' => @sandbox)
    assert job.is_a?(Step), 'reload_workflow must be a registered ScoutCoder task'

    first = run_task(@sandbox, full_report: true)
    assert_equal true, first['ok']
    seed_fixture!(@sandbox, 2) # identical live call after a source edit
    report = run_task(@sandbox, full_report: true)
    assert_equal true, report['ok']
    assert_equal File.realpath(@sandbox), report['root']
    assert report['purged_count'] >= 1, 'the compact receipt still reports the purge count'
    assert report['purged'].any? { |p| p.end_with?('lib/FxWf/sentinel.rb') },
           'full_report must include the inventory proving the lib file was purged'
    assert_equal report['purged_count'], report['purged'].length
    assert_equal 2, FxWf::VERSION, 'new content must be in effect after reload'
  end

  # (e) v3 consolidation B2: the default receipt is compact and bounded.
  # The full purged inventory stays available on explicit request (asserted
  # above); the default carries the count plus the scope/job-cache/
  # tool-schema effects, and must not embed the whole feature inventory.
  def test_default_receipt_is_compact_and_bounded
    seed_fixture!(@sandbox, 1)
    Workflow.require_workflow(File.join(@sandbox, 'workflow.rb'), silent: true)
    compact = run_task(@sandbox)
    assert_equal true, compact['ok']
    refute compact.key?('purged'), 'the default receipt must not embed the purge inventory'
    assert_kind_of Integer, compact['purged_count']
    assert_operator compact['purged_count'], :>=, 1
    assert_equal 'current_process', compact['scope']
    assert_equal false, compact['job_cache_invalidated']
    assert_equal false, compact['tool_schemas_rebuilt']
    # The fixture entrypoint is loaded through Workflow.require_workflow
    # (Kernel#load), which never caches workflow.rb as a Ruby feature
    # entry, so the pinned reload mode for this load style is
    # 're-evaluated'; 'required' is only reachable when the entrypoint
    # had been required as a feature (see test_workflow_reload.rb).
    assert_equal 're-evaluated', compact['reload']
    assert compact['entrypoint'].end_with?('workflow.rb')
    receipt = JSON.generate(compact)
    assert receipt.bytesize < 1200,
           "compact reload receipt must stay bounded (#{receipt.bytesize} bytes)"

    explicit = run_task(@sandbox, full_report: true)
    assert_instance_of Array, explicit['purged'], 'full_report restores the inventory'
    assert_equal compact['purged_count'], explicit['purged_count']
  end

  # (c) default root: no root -> ScoutCoder checkout, memo identity.
  def test_default_root_is_scoutcoder_checkout_and_memo_preserved
    before = ScoutCoder.target_workflow
    report = Dir.chdir(ROOT) { run_task }
    assert_equal true, report['ok']
    assert_equal File.realpath(ROOT), File.realpath(report['root'])
    assert report['entrypoint'].end_with?('workflow.rb')
    assert_equal 'ScoutCoder', report['workflow']
    assert ScoutCoder.target_workflow.equal?(before),
           '@@target_workflow must survive the default reload (same module object)'
  end

  # Both runtimes start with the same loaded code. Parent activation must
  # not update the child's definitions; the child must activate for itself.
  def test_reload_is_process_local
    seed_fixture!(@sandbox, 1)
    run_task(@sandbox)
    reader, writer = IO.pipe
    pid = fork do
      writer.close
      begin
        exit! 2 unless reader.read(1) == 'g'
        exit! 3 unless FxWf::VERSION == 1
        report = run_task(@sandbox)
        exit! 4 unless report['ok'] && FxWf::VERSION == 2
        exit! 0
      rescue StandardError => error
        warn "consumer reload failed: #{error.class}: #{error.message}"
        exit! 5
      end
    end
    reader.close
    seed_fixture!(@sandbox, 2)
    assert_equal true, run_task(@sandbox)['ok']
    assert_equal 2, FxWf::VERSION
    writer.write('g')
    writer.close
    _, status = Timeout.timeout(30) { Process.waitpid2(pid) }
    pid = nil
    assert status.success?, "independent consumer exit: #{status.inspect}"
  ensure
    reader.close if reader && !reader.closed?
    writer.close if writer && !writer.closed?
    if pid
      Process.kill('KILL', pid) rescue nil
      Process.waitpid(pid) rescue nil
    end
  end

  def test_current_root_from_nested_directory
    seed_fixture!(@sandbox)
    report = Dir.chdir(File.join(@sandbox, 'lib', 'FxWf')) { run_task('current') }
    assert_equal File.realpath(@sandbox), report['root']
    assert_equal 'current_process', report['scope']
  end

  # (d) bad root: ParameterException is the task's failure mode.
  def test_bad_root_raises_parameter_exception
    missing = File.join(@sandbox, 'no-such-dir')
    e = assert_raise(ParameterException) { run_task(missing) }
    assert_match(/does not exist/, e.message)

    seed_fixture!(@sandbox)
    File.delete(File.join(@sandbox, 'workflow.rb'))
    e2 = assert_raise(ParameterException) { run_task(@sandbox) }
    assert_match(/workflow\.rb/, e2.message)
  end
end
