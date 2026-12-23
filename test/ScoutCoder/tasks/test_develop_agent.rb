require 'test/unit'
require 'fileutils'
require 'tmpdir'
require File.expand_path('../../../test/test_helper', __dir__)

class DevelopAgentTest < Test::Unit::TestCase
  def setup
    @root = Dir.mktmpdir('develop-agent-test')
    File.write(File.join(@root, 'workflow.rb'), "module Root\n  extend Workflow\nend\n")
  end

  def teardown
    FileUtils.rm_rf(@root)
  end

  def test_prepare_creates_workflow_scaffold_once
    plan = ScoutCoder::DevelopAgent.prepare_agent_dir(@root, 'DemoAgent')
    assert_equal true, plan[:created]
    assert_equal File.join(@root, 'Agent', 'DemoAgent'), plan[:agent_dir]
    assert File.directory?(plan[:agent_dir])

    source = File.read(plan[:workflow_file])
    assert_match(/^\s*module DemoAgent\b/, source)
    assert_match(/^\s*extend Workflow\b/, source)
    assert_match(/^\s*DemoAgent\.extend LiveWorkflow\b/, source)
    RubyVM::AbstractSyntaxTree.parse(source)
  end

  def test_existing_agent_directory_is_not_overwritten
    plan = ScoutCoder::DevelopAgent.prepare_agent_dir(@root, 'DemoAgent')
    sentinel = "module DemoAgent\n  extend Workflow\nend\n# sentinel\n"
    File.write(plan[:workflow_file], sentinel)

    second = ScoutCoder::DevelopAgent.prepare_agent_dir(@root, 'DemoAgent')
    assert_equal false, second[:created]
    assert_equal plan[:agent_dir], second[:agent_dir]
    assert_equal sentinel, File.read(second[:workflow_file])
  end

  def test_existing_directory_without_workflow_raises
    dir = File.join(@root, 'Agent', 'DemoAgent')
    FileUtils.mkdir_p(dir)
    assert_raise(ParameterException) do
      ScoutCoder::DevelopAgent.prepare_agent_dir(@root, 'DemoAgent')
    end
  end

  def test_invalid_agent_names_raise
    ['', 'demo_agent', '../DemoAgent', 'Demo/Agent', 'Demo-Agent', 'Demo Agent'].each do |name|
      assert_raise(ParameterException) do
        ScoutCoder::DevelopAgent.validate_agent_name!(name)
      end
    end
  end

  def test_execute_passes_agent_directory_and_prompt_to_runner
    calls = []
    runner = lambda do |agent_dir, prompt|
      calls << [agent_dir, prompt]
      'child summary'
    end

    result = ScoutCoder::DevelopAgent.execute(root: @root, agent_name: 'DemoAgent',
                                              prompt: 'Develop the demo', runner: runner)
    assert_equal 'child summary', result
    assert_equal [[File.join(@root, 'Agent', 'DemoAgent'), 'Develop the demo']], calls
    assert File.file?(File.join(@root, 'Agent', 'DemoAgent', 'workflow.rb'))
  end

  def test_empty_prompt_raises_before_preparing_agent
    assert_raise(ParameterException) do
      ScoutCoder::DevelopAgent.execute(root: @root, agent_name: 'DemoAgent', prompt: '  ')
    end
    assert !File.exist?(File.join(@root, 'Agent', 'DemoAgent')),
           'an empty prompt must not create the Agent directory'
  end

  def test_project_root_walks_up_to_workflow_file
    nested = File.join(@root, 'Agent', 'DemoAgent')
    FileUtils.mkdir_p(nested)
    result = Dir.chdir(nested) { ScoutCoder::DevelopAgent.project_root }
    assert_equal File.realpath(@root), result
  end

  def test_task_is_registered_with_declared_inputs
    assert ScoutCoder.tasks.include?(:develop_agent),
           'develop_agent must be a registered ScoutCoder task'
    job = ScoutCoder.job(:develop_agent, nil, 'agent_name' => 'DemoAgent', 'prompt' => 'hi')
    assert_kind_of Step, job
  end
end
