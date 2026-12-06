# frozen_string_literal: true

require "json"
require "rspec/core"

require_relative "protocol"
require_relative "json_rows_formatter"
require_relative "hooks"
require_relative "env_number"
require_relative "diagnostics"
require_relative "worker"

module TurboTests
  # The fork pool's child: boots once, forks every worker, then stays alive
  # only to reap them and report each exit to the parent.
  #
  # Control rows (to the parent): rows emitted while preloading (e.g. an
  # error loading spec_helper), config, env_number, forked, worker_exited,
  # error.
  module Preloader
    module_function

    def main(env = ENV)
      $stdout.sync = true
      $stderr.sync = true
      control_fd = Integer(env.fetch("TURBO_TESTS_CONTROL_FD"))
      @parent_alive = env["TURBO_TESTS_PARENT_FD"] && IO.for_fd(Integer(env["TURBO_TESTS_PARENT_FD"]), "r")
      @worker_fds = env.fetch("TURBO_TESTS_PIPES").split(";").map { |fds| fds.split(",").map { |fd| Integer(fd) } }
      ENV[Protocol::ROWS_FD_ENV] = control_fd.to_s
      @control = Protocol.default_writer($stdout)

      first = boot(env)
      exit(1) if first.nil?

      fork_workers(first)
      exit(reap)
    end

    # Returns the first worker's TEST_ENV_NUMBER, nil when preloading failed.
    def boot(env)
      RSpec::Core::Runner.disable_autorun! if RSpec::Core::Runner.respond_to?(:disable_autorun!)
      Worker.hide_own_frames
      Worker.nice(env)
      Hooks.load_project_file
      initial_seed = RSpec.configuration.seed
      Worker.configure_base(Worker.base_args(env), env["TURBO_TESTS_PRELOAD"])
      silence = RSpec.configuration.silence_filter_announcements
      if RSpec.world.wants_to_quit
        write(type: "error", message: "Preloading failed (see the error above).", reported: true)
        return nil
      end

      seed = Worker.seed_from(env)
      @kernel_seeded = Worker.kernel_seeded?
      Worker.apply_seed(seed, initial_seed)
      write(Worker.config_row(silence))

      first = env["TURBO_TESTS_FIRST_ENV_NUMBER"]
      first = EnvNumber.probe if first.nil? || env["TURBO_TESTS_PROBE"] == "1"
      write(type: "env_number", value: first, probed: env["TURBO_TESTS_PROBE"] == "1")

      TurboTests.hooks.run_before_fork
      warmup
      first
    rescue EnvNumber::Ambiguous => e
      write(type: "error", message: e.message)
      nil
    rescue Exception => e # rubocop:disable Lint/RescueException
      raise if e.is_a?(SystemExit) || e.is_a?(Interrupt)

      write(type: "error", message: "An error occurred while preloading: #{e.class}: #{e.message}", backtrace: e.backtrace)
      nil
    end

    def warmup
      warmed = Process.respond_to?(:warmup) ? Process.warmup : nil
      unless warmed
        GC.start
        if GC.respond_to?(:compact)
          begin
            GC.compact
          rescue NotImplementedError
            nil
          end
        end
      end
    end

    def fork_workers(first)
      @pids = {}
      open_fds = @worker_fds.dup
      numbers = EnvNumber.numbers(first, @worker_fds.size)
      @worker_fds.each_with_index do |fds, index|
        number = numbers[index]
        pid = Process.fork do
          worker(index + 1, fds, open_fds - [fds], number)
        end
        @pids[pid] = index + 1
        write(type: "forked", worker: index + 1, pid: pid, test_env_number: number)
        fds.each { |fd| close_fd(fd) }
        open_fds.delete(fds)
      end
      # Workers handle INT themselves; the preloader must outlive them.
      trap("INT") {}
    end

    def worker(number, fds, other_fds, test_env_number)
      jobs_fd, rows_fd, out_fd = fds
      Protocol.reset_rows_io
      other_fds.flatten.each { |fd| close_fd(fd) }
      @parent_alive.close if @parent_alive && !@parent_alive.closed?

      ENV["TEST_ENV_NUMBER"] = test_env_number
      ENV["TURBO_TESTS_WORKER"] = number.to_s
      ENV[Protocol::ROWS_FD_ENV] = rows_fd.to_s
      ENV.delete("TURBO_TESTS_PIPES")
      ENV.delete("TURBO_TESTS_CONTROL_FD")

      # Not on fd 0: stdin stays the preloader's /dev/null (see Worker.take_jobs_from_stdin).
      jobs = IO.for_fd(jobs_fd, "r")
      jobs.close_on_exec = true
      out = IO.for_fd(out_fd, "w")
      $stdout.reopen(out)
      out.close
      $stdout.sync = true

      # Ruby reseeds the random generator in a forked child.
      Kernel.srand(RSpec.configuration.seed) if @kernel_seeded
      TurboTests.hooks.run_after_fork(number)
      status = Worker.new(ENV, booted: true, jobs: jobs).run
      exit(status)
    rescue Exception => e # rubocop:disable Lint/RescueException
      raise if e.is_a?(SystemExit)
      exit!(1) if e.is_a?(Errno::EPIPE)

      $stderr.puts "turbo_tests: worker #{number} failed after fork: #{e.class}: #{e.message}"
      $stderr.puts e.backtrace.join("\n") if e.backtrace
      exit!(1)
    end

    # Workers are reaped by pid. wait2(-1) is avoided: on Ruby 2.7 its
    # SIGCHLD-based implementation loses a child's exit when another thread
    # waits on a specific pid (a Process.detach started by the application).
    # The parent holds the only write end of @parent_alive and never writes:
    # readability (EOF) means it exited or was killed while workers still run.
    def reap
      @parent_gone = false
      kill_deadline = nil
      chld_r, chld_w = IO.pipe
      prev_chld = begin
        trap("CHLD") do
          begin
            chld_w.write_nonblock("C")
          rescue StandardError
            nil
          end
        end
      rescue ArgumentError
        nil
      end
      until @pids.empty?
        reaped = false
        @pids.keys.each do |pid|
          result = begin
            Process.wait2(pid, Process::WNOHANG)
          rescue Errno::ECHILD
            [pid, nil]
          rescue Interrupt
            nil
          end
          next unless result

          reaped = true
          number = @pids.delete(pid)
          status = result[1]
          write(type: "worker_exited", worker: number, pid: pid,
                exitstatus: status && status.exitstatus, termsig: status && status.termsig)
        end
        break if @pids.empty?

        if kill_deadline && Diagnostics.monotonic >= kill_deadline
          signal_workers("KILL")
          kill_deadline = nil
        end
        next if reaped

        if wait_for_events(chld_r, 0.05)
          @parent_gone = true
          signal_workers("TERM")
          kill_deadline = Diagnostics.monotonic + 5.0
        end
      end
      @parent_gone ? 1 : 0
    ensure
      begin
        trap("CHLD", prev_chld || "DEFAULT") if prev_chld
      rescue ArgumentError
        nil
      end
      chld_r.close if chld_r && !chld_r.closed?
      chld_w.close if chld_w && !chld_w.closed?
    end

    def wait_for_events(chld_r, timeout)
      ios = [chld_r]
      parent_open = @parent_alive && !@parent_alive.closed?
      ios << @parent_alive if parent_open
      ready = IO.select(ios, nil, nil, timeout)
      return false unless ready

      if ready[0].include?(chld_r)
        begin
          chld_r.read_nonblock(64, exception: false)
        rescue IOError
          nil
        end
      end
      if parent_open && ready[0].include?(@parent_alive)
        @parent_alive.close
        return true
      end
      false
    rescue IOError, SystemCallError
      parent_open
    end

    def signal_workers(signal)
      @pids.each_key do |pid|
        begin
          Process.kill(signal, pid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
      end
    end

    def write(row)
      @control.write(row)
    rescue IOError, SystemCallError
      nil
    end

    def close_fd(fd)
      IO.for_fd(fd).close
    rescue SystemCallError, IOError, ArgumentError
      nil
    end
  end
end
