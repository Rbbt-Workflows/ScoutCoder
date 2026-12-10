require 'test/unit'
require 'tmpdir'
require_relative '../../lib/ScoutCoder/test_file_support'

# Real standard-library unittest processes, no substitute Scout dependencies.
class NativePythonReceiptsTest < Test::Unit::TestCase
  def check(source, classification, tests, passed)
    Dir.mktmpdir('scoutcoder-python-receipt') do |root|
      file = File.join(root, 'test_fixture.py')
      File.write(file, source)
      receipt = ScoutCoder::TestFileSupport.run_file(file, timeout_seconds: 5)
      assert_equal classification, receipt['exit_class'], receipt.inspect
      assert_equal tests, receipt['tests']
      assert_equal passed, receipt['passed']
      assert_equal 'not_applicable_python', receipt['workflow_load_status']
      assert_false File.directory?(File.join(root, '__pycache__'))
    end
  end

  def test_pass
    check("import unittest\nclass Case(unittest.TestCase):\n def test_ok(self): self.assertEqual(1,1)\n", 'clean_pass', 1, true)
  end

  def test_assertion_failure
    check("import unittest\nclass Case(unittest.TestCase):\n def test_bad(self): self.assertEqual(1,2)\n", 'assertion_failure', 1, false)
  end

  def test_empty
    check("import unittest\n", 'no_tests', 0, false)
  end

  def test_import_failure
    check("import nonexistent_scoutcoder_test_dependency\n", 'load_error', 0, false)
  end

  def test_signaled
    check("import os, signal\nos.kill(os.getpid(), signal.SIGKILL)\n", 'signaled', 0, false)
  end
end
