require 'tmpdir'
require 'fileutils'
require 'minitest/autorun'

# Load ScoutCoder in a project containing workflows but not itself a
# workflow. Its optional authoring path kinds must not be required for
# the explicitly exported reload operation.
class ScoutCoderReloadWorkflowTest < Minitest::Test
  CHECKOUT = File.expand_path('../..', __dir__)

  def test_reload_from_project_without_owning_workflow
    Dir.mktmpdir('scoutcoder-reload-') do |project|
      Dir.chdir(project) do
        require File.join(CHECKOUT, 'workflow.rb')
        root = File.join(project, 'workflows', 'ReloadWorkflowFixture')
        FileUtils.mkdir_p(File.join(root, 'lib'))
        File.write(File.join(root, 'workflow.rb'), <<~SOURCE)
          module ReloadWorkflowFixture
            extend Workflow
          end
          require_relative 'lib/tasks'
        SOURCE
        source_file = File.join(root, 'lib', 'tasks.rb')
        File.write(source_file, <<~SOURCE)
          module ReloadWorkflowFixture
            task :existing => :string do
              'original'
            end
            export :existing
          end
        SOURCE
        workflow = Workflow.require_workflow(File.join(root, 'workflow.rb'))
        assert_equal 'ReloadWorkflowFixture', workflow.name
        workflow.directory = Path.setup(File.join(root, 'jobs'))
        old_step = workflow.job(:existing)
        assert_equal 'original', old_step.exec
        assert_equal 'original', old_step.run
        assert old_step.done?

        File.write(source_file, <<~SOURCE)
          module ReloadWorkflowFixture
            task :existing => :string do
              'updated'
            end
            export :existing
            task :added => :string do
              'new task'
            end
            export_exec :added
            task :internal => :string do
              'not exported'
            end
          end
        SOURCE
        receipt = ScoutCoder.job(:reload_workflow, nil, root: root, full_report: true).exec
        assert_equal true, receipt['ok']
        assert_equal 'ReloadWorkflowFixture', receipt['workflow']
        assert_equal File.realpath(root), receipt['root']
        assert_includes receipt['purged'].map { |file| File.realpath(file) }, File.realpath(source_file)
        assert_equal receipt['purged'].size, receipt['purged_count']
        assert_equal false, receipt['job_cache_invalidated']
        assert_equal true, receipt['step_cache_invalidated']

        assert_same workflow, Workflow.workflows.find { |wf| wf.name == 'ReloadWorkflowFixture' }
        new_step = workflow.job(:existing)
        refute_same old_step, new_step
        assert new_step.done?, 'reload must not remove persisted results'
        assert_equal 'original', new_step.run
        assert_equal 'updated', new_step.exec
        updated = ScoutCoder.job(:debug_task, nil, workflow: workflow.name, task: 'existing', clean: true).exec
        assert_equal 'done', updated[:status], updated.inspect
        assert_equal 'updated', updated[:output]
        assert_equal false, updated[:cache_replay]
        assert_includes workflow.all_exports, :existing
        assert_includes workflow.all_exports, :added
        names = ScoutCoder.job(:list_tasks, nil, workflow: workflow.name, compact: true).exec
        assert_includes names, 'added'
        tasks = ScoutCoder.job(:list_tasks, nil, workflow: workflow.name).exec
        declarations = tasks.to_h { |entry| [entry[:name], entry[:declared_export]] }
        assert_equal({'added' => true, 'existing' => true, 'internal' => false}, declarations)
        assert_equal %w[added existing], LLM.workflow_tools(workflow).keys.map(&:to_s).sort
        internal = ScoutCoder.job(:task_inputs, nil, workflow: workflow.name, task: 'internal').exec
        assert_equal false, internal[:declared_export]
        result = ScoutCoder.job(:debug_task, nil, workflow: workflow.name, task: 'added').exec
        assert_equal 'done', result[:status], result.inspect
        assert_equal 'new task', result[:output]
        assert_equal 'live_exec', result[:execution_mode]

        error = assert_raises(ParameterException) { ScoutCoder.job(:reload_workflow).exec }
        assert_match(/No owning workflow.rb/, error.message)

        # A newly created checkout has no registered module yet.
        new_root = File.join(project, 'custom', 'FirstLoadFixture')
        FileUtils.mkdir_p(new_root)
        File.write(File.join(new_root, 'workflow.rb'), <<~SOURCE)
          module FirstLoadFixture
            extend Workflow
            task :hello => :string do
              'hello'
            end
            export_exec :hello
          end
        SOURCE
        first = ScoutCoder.job(:reload_workflow, nil, root: new_root).exec
        assert_equal 'FirstLoadFixture', first['workflow']
        assert_includes Workflow.workflows, FirstLoadFixture
        names = ScoutCoder.job(:list_tasks, nil, workflow: 'FirstLoadFixture', compact: true).exec
        assert_includes names, 'hello'
        refute first.key?('purged')
        assert_equal true, first['step_cache_invalidated']
        result = ScoutCoder.job(:debug_task, nil, workflow: 'FirstLoadFixture', task: 'hello').exec
        assert_equal 'hello', result[:output]

        # Child-loader form: the entrypoint is itself a required feature.
        require File.join(new_root, 'workflow.rb')
        File.write(File.join(new_root, 'workflow.rb'), <<~SOURCE)
          module FirstLoadFixture
            extend Workflow
            task :hello => :string do
              'hello again'
            end
            export_exec :hello
          end
        SOURCE
        second = Dir.chdir(new_root) { ScoutCoder.job(:reload_workflow).exec }
        assert_equal 'required', second['reload']
        assert_equal 'FirstLoadFixture', second['workflow']
        result = ScoutCoder.job(:debug_task, nil, workflow: 'FirstLoadFixture', task: 'hello').exec
        assert_equal 'hello again', result[:output]
      end
    end
  end
end
