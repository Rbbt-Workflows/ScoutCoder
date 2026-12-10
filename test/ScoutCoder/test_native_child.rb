require 'test/unit'
require 'tmpdir'
require_relative '../../lib/ScoutCoder/native_child'

class NativeChildTest < Test::Unit::TestCase
  Runner = ScoutCoder::NativeChild

  def run_ruby(code, timeout: 3)
    Runner.run(RbConfig.ruby, '-e', code, chdir: Dir.pwd,
               timeout_seconds: timeout, grace_seconds: 0.2)
  end

  def test_large_stdout_and_stderr_do_not_deadlock
    out, err, status, timed_out = run_ruby('$stdout.write("a" * 262144); $stderr.write("b" * 262144)')
    assert status.success?
    assert_equal false, timed_out
    assert_equal 'a' * 262144, out
    assert_equal 'b' * 262144, err
  end

  def test_nonzero_exit_is_not_a_timeout
    out, err, status, timed_out = run_ruby('warn "failure"; exit 7')
    assert_equal '', out
    assert_equal "failure\n", err
    assert_equal 7, status.exitstatus
    assert_equal false, timed_out
  end

  def test_timeout_and_partial_output
    out, err, status, timed_out = run_ruby('$stdout.sync=true; puts "started"; trap("TERM") {}; sleep 20', timeout: 0.25)
    assert timed_out
    assert status.signaled?
    assert_equal "started\n", out
    assert_equal '', err
  end

  def test_load_stage_is_not_inferred_from_process_exit
    Dir.mktmpdir do |root|
      file = File.join(root, 'probe.rb')
      File.write(file, 'puts "probe ran"')
      File.write(File.join(root, 'workflow.rb'), 'raise "missing dependency"')
      out, err, status, timed_out, stage = Runner.run_workflow_file(file, checkout: root, timeout_seconds: 3)
      assert_equal false, status.success?
      assert_equal false, timed_out
      assert_equal 'loading_workflow', stage
      assert_equal '', out
      assert_include err, 'missing dependency'
      File.write(File.join(root, 'workflow.rb'), 'NativeFixture = 1')
      out, err, status, timed_out, stage = Runner.run_workflow_file(file, checkout: root, timeout_seconds: 3)
      assert status.success?
      assert_equal 'workflow_loaded', stage
      assert_equal "probe ran\n", out
      assert_equal '', err
    end
  end

  def test_normal_leader_exit_terminates_remaining_process_group
    Dir.mktmpdir do |root|
      late = File.join(root, 'late-write')
      code = <<~RUBY
        reader, writer = IO.pipe
        fork do
          reader.close
          trap('TERM') { }
          writer.write('ready')
          writer.close
          sleep 0.8
          File.write(#{late.inspect}, 'escaped cleanup')
        end
        writer.close
        raise 'child not ready' unless reader.read == 'ready'
        reader.close
        puts 'leader completed'
      RUBY
      out, err, status, timed_out = run_ruby(code)
      assert status.success?, err
      assert_equal false, timed_out
      assert_equal "leader completed\n", out
      sleep 0.9
      assert_false File.exist?(late), 'descendant must not survive normal leader exit'
    end
  end

  def test_signal_is_not_timeout
    _out, _err, status, timed_out = run_ruby('Process.kill("KILL", Process.pid)')
    assert status.signaled?
    assert_equal Signal.list.fetch('KILL'), status.termsig
    assert_equal false, timed_out
  end

  def test_spawn_failure_is_not_timeout
    assert_raise(Errno::ENOENT) do
      Runner.run('/nonexistent-scoutcoder-command', chdir: Dir.pwd, timeout_seconds: 1)
    end
  end

  def test_loader_exit_zero_does_not_establish_artifact_execution
    Dir.mktmpdir do |root|
      file = File.join(root, 'probe.rb')
      File.write(file, 'raise "must not run"')
      File.write(File.join(root, 'workflow.rb'), 'exit 0')
      out, err, status, timed_out, stage, phase = Runner.run_workflow_file(file, checkout: root, timeout_seconds: 3)
      assert status.success?
      assert_equal false, timed_out
      assert_equal 'loading_workflow', stage
      assert_equal 'loading_workflow', phase
      assert_equal '', out
      assert_equal '', err
    end
  end

  def test_artifact_return_distinguished_from_failed_load
    Dir.mktmpdir do |root|
      file = File.join(root, 'probe.rb')
      File.write(File.join(root, 'workflow.rb'), 'OwnerReady = true')
      File.write(file, 'raise "probe failed"')
      _out, err, status, timed_out, stage, phase = Runner.run_workflow_file(file, checkout: root, timeout_seconds: 3)
      assert_false status.success?
      assert_equal false, timed_out
      assert_equal 'workflow_loaded', stage
      assert_equal 'artifact_load_started', phase
      assert_include err, 'probe failed'
      File.write(file, 'raise "owner missing" unless OwnerReady')
      _out, err, status, timed_out, stage, phase = Runner.run_workflow_file(file, checkout: root, timeout_seconds: 3)
      assert status.success?, err
      assert_equal false, timed_out
      assert_equal 'workflow_loaded', stage
      assert_equal 'artifact_returned', phase
    end
  end

  def test_empty_test_file_never_discovers_other_checkout_tests
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'workflow.rb'), '# no workflow code needed for this runner fixture')
      file = File.join(root, 'test_empty.rb')
      marker = File.join(root, 'other-test-loaded')
      File.write(file, "require 'test/unit'\n")
      File.write(File.join(root, 'test_unrelated.rb'), "File.write(#{marker.inspect}, 'unrelated')\n")
      out, err, status, timed_out, stage, phase = Runner.run_workflow_file(file, checkout: root, timeout_seconds: 3, test_file: true)
      assert status.success?, err
      assert_equal false, timed_out
      assert_equal 'workflow_loaded', stage
      assert_equal 'artifact_returned', phase
      assert_false File.exist?(marker)
      assert_no_match(/\d+ tests?,/, out)
    end
  end

  def test_single_file_test_unit_runs_its_own_assertions
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'workflow.rb'), 'OwnerReady = true')
      file = File.join(root, 'test_one.rb')
      File.write(file, <<~RUBY)
        require 'test/unit'
        class OneCase < Test::Unit::TestCase
          def test_owner
            assert_equal true, OwnerReady
          end
        end
      RUBY
      out, err, status, timed_out, stage, phase = Runner.run_workflow_file(file, checkout: root, timeout_seconds: 3, test_file: true)
      assert status.success?, err
      assert_equal false, timed_out
      assert_equal 'artifact_returned', phase
      assert_match(/1 tests?, 1 assertions?, 0 failures?, 0 errors?/, out)
    end
  end

end
