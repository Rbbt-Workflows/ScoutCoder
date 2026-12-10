require 'tempfile'
require 'rbconfig'

module ScoutCoder
  # Trusted native execution, not a sandbox. Spool both streams to files so
  # a child cannot block on a full pipe while the parent waits for its exit.
  # Return complete streams for the existing receipt contract. Timeout is a
  # deadline for execution, followed by a bounded process-group grace period.
  module NativeChild
    module_function

    def run(*argv, chdir:, timeout_seconds: 120, env: {}, grace_seconds: 10)
      raise ArgumentError, 'timeout_seconds must be positive' unless timeout_seconds.to_f > 0
      Tempfile.create('scoutcoder-out') do |out|
        Tempfile.create('scoutcoder-err') do |err|
          out.binmode
          err.binmode
          pid = Process.spawn(env, *argv, chdir: chdir.to_s, out: out, err: err,
                              in: File::NULL, pgroup: true)
          status = nil
          timed_out = false
          begin
            deadline = monotonic + timeout_seconds
            loop do
              _, status = Process.waitpid2(pid, Process::WNOHANG)
              break if status
              if monotonic >= deadline
                timed_out = true
                break
              end
              sleep 0.05
            end
          ensure
            # The invocation owns its process group, even after the leader
            # exits successfully. A descendant retaining a spool descriptor
            # must not continue writing after the receipt is produced.
            # Descendants that deliberately leave the group are not managed.
            if group_alive?(pid)
              signal_group('TERM', pid)
              grace = monotonic + grace_seconds
              while group_alive?(pid) && monotonic < grace
                _, status = Process.waitpid2(pid, Process::WNOHANG) unless status
                sleep 0.05
              end
              signal_group('KILL', pid) if group_alive?(pid)
            end
            unless status
              begin
                _, status = Process.waitpid2(pid)
              rescue Errno::ECHILD
                nil
              end
            end
          end
          out.rewind
          err.rewind
          [out.read.force_encoding(Encoding::UTF_8).scrub, err.read.force_encoding(Encoding::UTF_8).scrub, status, timed_out]
        end
      end
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def signal_group(signal, pid)
      Process.kill(signal, -pid)
    rescue Errno::ESRCH
      nil
    end

    def group_alive?(pid)
      signal_group(0, pid) != nil
    end

    # The stage marker lives outside stdout/stderr. Existing workflow_loaded
    # fields identify the checkout, not proof that its loader completed.
    # The sixth tuple element records artifact loading/return separately.
    # Starting load is not proof every line ran; tests may run in at_exit.
    def run_workflow_file(file, checkout:, timeout_seconds:, test_file: false)
      Tempfile.create('scoutcoder-load-stage') do |stage|
        loader = <<~'CHILD'
          $LOAD_PATH.unshift(File.expand_path('lib', Dir.pwd))
          File.write(ENV.fetch('SCOUTCODER_LOAD_STAGE'), 'loading_workflow')
          require './workflow'
          File.write(ENV.fetch('SCOUTCODER_LOAD_STAGE'), 'workflow_loaded')
          File.write(ENV.fetch('SCOUTCODER_LOAD_STAGE'), 'artifact_load_started')
          file = ARGV.fetch(0)
          if ENV['SCOUTCODER_TEST_FILE'] == '1'
            # Run Test::Unit as a single file, not as `ruby -e` with no
            # subclasses (which triggers recursive discovery of the checkout).
            $0 = file
            ARGV.shift
          end
          load file
          File.write(ENV.fetch('SCOUTCODER_LOAD_STAGE'), 'artifact_returned')
        CHILD
        result = run(RbConfig.ruby, '-e', loader, file.to_s,
                     chdir: checkout, timeout_seconds: timeout_seconds,
                     env: {'SCOUTCODER_LOAD_STAGE' => stage.path,
                           'SCOUTCODER_TEST_FILE' => test_file ? '1' : '0'})
        stage.rewind
        phase = stage.read
        phase = 'not_started' if phase.empty?
        loaded = %w[artifact_load_started artifact_returned].include?(phase) ? 'workflow_loaded' : phase
        result + [loaded, phase]
      end
    end

    def concise_error(message, limit: 600)
      value = message.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      return value if value.bytesize <= limit
      value.byteslice(0, limit).scrub + ' ... (truncated)'
    end
  end
end
