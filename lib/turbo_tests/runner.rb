# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "securerandom"
require "shellwords"

module TurboTests
  # Single-pool parallel runner: spawns one `rspec` process per static group
  # running RSpec's real formatter + SummaryFormatter, aggregates native
  # summary counts in the parent, and bounds shutdown with --exit-timeout.
  class Runner
    LIB = File.expand_path("..", __dir__)
    SUMMARY_FORMATTER = "TurboTests::SummaryFormatter"
    POLL_INTERVAL = 0.05
    DRAIN_GRACE = 1.0
    TERM_GRACE = 5.0
    KILL_GRACE = 5.0
    FILTER_ARGS = /\A(?:-e|--example|-t|--tag|--only-failures|--next-failure)(?:=|\z)/.freeze

    Slot = Struct.new(
      :id, :job, :pid, :pgid, :io, :buffer, :reader, :env_number, :command,
      :started_at, :rspec_closed, :exit_info, :exit_finalized, :deadline, :deadline_kind,
      :drain_deadline, :hung, :crashed, :summary, :output
    )

    def self.run(opts = {})
      options = opts.is_a?(Options) ? opts : Options.from_hash(opts)
      new(options).run
    end

    def self.windows?
      RbConfig::CONFIG["host_os"] =~ /mswin|mingw|cygwin/ ? true : false
    end

    def self.rspec_command(env = ENV)
      executable = env["RSPEC_EXECUTABLE"]
      return split_executable(executable) if executable && !executable.strip.empty?
      return [RbConfig.ruby, env["BUNDLE_BIN_PATH"], "exec", "rspec"] if env["BUNDLE_BIN_PATH"] && !env["BUNDLE_BIN_PATH"].empty?

      ["rspec"]
    end

    def self.split_executable(executable)
      return executable.split if windows?

      Shellwords.split(executable)
    rescue ArgumentError => e
      raise Error, "invalid RSPEC_EXECUTABLE: #{e.message}"
    end

    def initialize(options, out: $stdout, err: $stderr)
      @options = options
      @out = out
      @err = err
      @options.start_time ||= RSpec::Core::Time.now
      @options.workers ||= Options.default_workers
      @options.formatters = [{name: "progress", outputs: ["-"]}] if @options.formatters.nil? || @options.formatters.empty?
      @own_groups = !self.class.windows? && !tty?
      @io_map = {}
      @slots = []
      @exit_codes = []
      @runtimes = {}
      @worker_errors = 0
      @interrupts = 0
      @terminated = false
      @killing_all = false
      @output_broken = false
      @signals = +""
      @signal_reader = nil
      @signal_writer = nil
      @previous_handlers = nil
      @opened_files = []
    end

    def run
      rspec_options = Files.rspec_options(@options.rspec_args)
      entries = Files.resolve(@options)
      @seed = pick_seed(rspec_options)
      @job_args = build_job_args(rspec_options)
      validate_groups

      runtimes = RuntimeLog.load(RuntimeLog.candidates(@options))
      scheduler = Scheduler.new(entries, runtimes, workers: @options.workers, groups: @options.groups,
                                only_group: @options.only_group, group_by: @options.group_by)
      jobs = scheduler.jobs
      @stream_direct = jobs.size == 1 && output_files.empty?

      first = @options.first_env_number
      env_numbers = (1..jobs.size).map { |i| i == 1 ? first : i.to_s }
      print_banner(jobs.size, scheduler.entries_count, env_numbers)

      if jobs.empty?
        write_all_outputs("\nFinished in 0.0 seconds\n0 examples, 0 failures\n")
        return 0
      end

      status = execute_jobs(jobs, env_numbers)
      print_aggregated_output unless @stream_direct
      print_failed_groups if @options.print_failed_group
      RuntimeLog.save(RuntimeLog.save_path(@options), @runtimes) unless @options.record_runtime == false || @runtimes.empty?
      status
    ensure
      close_opened_files
    end

    private

    def execute_jobs(jobs, env_numbers)
      install_signal_handlers
      launch_all(jobs, env_numbers)
      print_verbose if @options.verbose
      iterate until @slots.all? { |s| s.exit_finalized && s.io.nil? }
      exit_status
    ensure
      signal_all("TERM") unless @slots.all?(&:exit_info)
      @io_map.each_key { |io| close_io(io) unless io.equal?(@signal_reader) }
      @io_map.clear
      restore_signal_handlers
      close_io(@signal_reader)
      close_io(@signal_writer)
      @out.flush if @out.respond_to?(:flush) && !@output_broken
    end

    def launch_all(jobs, env_numbers)
      base_cmd = self.class.rspec_command
      rubylib = [LIB, ENV["RUBYLIB"]].reject { |v| v.nil? || v.empty? }.join(File::PATH_SEPARATOR)
      rubyopt = build_rubyopt

      jobs.each_with_index do |job, idx|
        id = idx + 1
        env_num = env_numbers[idx]
        prefix = SecureRandom.uuid
        out_r, out_w = IO.pipe
        out_r.binmode
        out_w.binmode

        env = {
          "TEST_ENV_NUMBER" => env_num,
          "TURBO_TESTS_WORKER" => id.to_s,
          Protocol::PREFIX_ENV => prefix,
          "RUBYLIB" => rubylib,
          "RUBYOPT" => rubyopt
        }
        command = base_cmd + @job_args + job.files
        command = ["nice"] + command if @options.nice && !self.class.windows?
        spawn_opts = {in: File::NULL, out: out_w, err: :err}
        spawn_opts[:pgroup] = true if @own_groups

        slot = Slot.new(id, job, nil, nil, out_r, Protocol::LineBuffer.new, Protocol::Reader.new(prefix),
                        env_num, command, monotonic, false, nil, false, nil, nil, nil, false, false, nil, "".b)
        begin
          pid = Process.spawn(env, *command, spawn_opts)
          slot.pid = pid
          slot.pgid = @own_groups ? pid : nil
          @io_map[out_r] = slot
        rescue SystemCallError => e
          close_io(out_r)
          slot.io = nil
          slot.exit_info = :spawn_error
          slot.exit_finalized = true
          slot.crashed = true
          @worker_errors += 1
          @err.puts "turbo_tests: could not start rspec: #{e.class}: #{e.message}"
          @exit_codes << 1
        ensure
          close_io(out_w)
        end
        @slots << slot
      end
    end

    def iterate
      ios = @io_map.keys
      ready = ios.empty? ? sleep_for(next_timeout) : IO.select(ios, nil, nil, next_timeout)
      ready[0].each { |io| read_io(io) } if ready
      handle_signals
      reap
      check_deadlines
    end

    def read_io(io)
      if io.equal?(@signal_reader)
        chunk = io.read_nonblock(64, exception: false)
        @signals << chunk if chunk.is_a?(String)
        return
      end

      slot = @io_map[io]
      return unless slot

      chunk = io.read_nonblock(65_536, exception: false)
      return if chunk == :wait_readable
      return finish_io(io, slot) if chunk.nil?

      slot.buffer << chunk
      slot.buffer.each_line { |line| process_line(slot, line) }
    rescue IOError, Errno::EIO, Errno::ECONNRESET, Errno::EBADF
      finish_io(io, slot) if slot
    end

    def finish_io(io, slot)
      @io_map.delete(io)
      rest = slot.buffer.flush
      process_line(slot, rest) unless rest.empty?
      close_io(io)
      slot.io = nil
      finalize_exit(slot) if slot.exit_info && !slot.exit_finalized
    end

    def process_line(slot, line)
      slot.reader.parse_line(line).each do |kind, value|
        if kind == :row
          handle_row(slot, value)
        else
          capture_output(slot, value)
        end
      end
    end

    def capture_output(slot, text)
      return if text.nil? || text.empty?

      text = text.gsub("\r\n".b, "\n".b) if self.class.windows?
      if @stream_direct
        write_out(text)
      else
        slot.output << text
      end
    end

    def handle_row(slot, row)
      case row[:type].to_s
      when "summary"
        slot.summary = row
      when "close"
        slot.rspec_closed = true
        start_exit_deadline(slot) unless slot.exit_info
      end
    end

    def reap
      @slots.each do |slot|
        next if slot.pid.nil? || slot.exit_info

        res = begin
          Process.wait2(slot.pid, Process::WNOHANG)
        rescue Errno::ECHILD
          [slot.pid, nil]
        end
        next unless res

        slot.exit_info = res[1] || :unknown
        slot.deadline = nil
        kill_group(slot.pgid, "TERM") if slot.pgid
        if slot.io
          slot.drain_deadline = monotonic + DRAIN_GRACE
        else
          finalize_exit(slot)
        end
      end
    end

    def finalize_exit(slot)
      return if slot.exit_finalized

      slot.exit_finalized = true
      slot.drain_deadline = nil
      status = slot.exit_info
      code = status.respond_to?(:exitstatus) ? status.exitstatus : nil
      sig = status.respond_to?(:termsig) ? status.termsig : nil

      if slot.hung
        @worker_errors += 1
        @err.puts "Worker #{slot.id} did not exit #{format("%g", exit_timeout.to_f)}s after finishing RSpec; killed. Files: #{slot.job.files.join(" ")}"
      elsif slot.rspec_closed
        duration = monotonic - slot.started_at
        @exit_codes << code.to_i unless code.nil?
        file_times = slot.summary ? (slot.summary[:file_times] || {}) : {}
        record_runtimes(slot.job, duration, file_times)
      elsif !@killing_all
        label = sig ? "signal #{sig}" : (code ? code.to_s : "unknown")
        slot.crashed = true
        @worker_errors += 1
        @err.puts "Worker #{slot.id} exited with status #{label} before finishing. Files: #{slot.job.files.join(" ")}"
      end

      @exit_codes << code if code && code != 0 && !slot.hung && !slot.crashed && !@killing_all
    end

    def print_aggregated_output
      buf = +""
      @slots.each do |slot|
        next if slot.output.empty?

        text = slot.output.dup.force_encoding(Encoding::UTF_8).scrub
        buf << text
        buf << "\n" unless text.end_with?("\n")
      end

      examples = @slots.inject(0) { |s, slot| s + (slot.summary ? slot.summary[:examples].to_i : 0) }
      failures = @slots.inject(0) { |s, slot| s + (slot.summary ? slot.summary[:failures].to_i : 0) }
      pending = @slots.inject(0) { |s, slot| s + (slot.summary ? slot.summary[:pending].to_i : 0) }
      errors = @slots.inject(0) { |s, slot| s + (slot.summary ? slot.summary[:errors].to_i : 0) }
      elapsed = (RSpec::Core::Time.now - @options.start_time).to_f
      h = RSpec::Core::Formatters::Helpers

      totals = +"#{h.pluralize(examples, "example")}, #{h.pluralize(failures, "failure")}"
      totals << ", #{pending} pending" if pending > 0
      totals << ", #{h.pluralize(errors, "error")} occurred outside of examples" if errors > 0
      totals << ", #{h.pluralize(@worker_errors, "worker error")}" if @worker_errors > 0
      buf << "\nFinished in #{h.format_duration(elapsed)}\n#{totals}\n"

      write_all_outputs(buf)
    end

    def write_all_outputs(text)
      files = output_files
      if files.empty?
        write_out(text)
        return
      end

      files.each do |path|
        if path == "-"
          write_out(text)
        else
          FileUtils.mkdir_p(File.dirname(path)) unless File.directory?(File.dirname(path))
          file = File.open(path, "w")
          @opened_files << file
          file.write(text)
          file.flush
        end
      end
    end

    def output_files
      @options.formatters.flat_map { |f| Array(f[:outputs]) }.reject { |o| o == "-" }.uniq
    end

    def close_opened_files
      @opened_files.each do |f|
        begin
          f.close unless f.closed?
        rescue IOError, SystemCallError
          nil
        end
      end
      @opened_files.clear
    end

    def check_deadlines
      now = monotonic
      @slots.each do |slot|
        if slot.drain_deadline && now >= slot.drain_deadline
          slot.drain_deadline = nil
          finish_io(slot.io, slot) if slot.io
        end
        next unless slot.deadline && now >= slot.deadline

        case slot.deadline_kind
        when :exit, :cancel
          next if slot.exit_info

          slot.hung = true
          signal_slot(slot, "TERM")
          slot.deadline = now + TERM_GRACE
          slot.deadline_kind = :term
        when :term
          signal_slot(slot, "KILL")
          slot.deadline = now + KILL_GRACE
          slot.deadline_kind = :kill
        when :kill
          slot.deadline = nil
          slot.exit_info ||= :killed
          finish_io(slot.io, slot) if slot.io
          finalize_exit(slot)
        end
      end
    end

    def next_timeout
      nearest = nil
      @slots.each do |slot|
        d = slot.deadline
        nearest = d if d && (nearest.nil? || d < nearest)
        dr = slot.drain_deadline
        nearest = dr if dr && (nearest.nil? || dr < nearest)
      end
      nearest ? [[nearest - monotonic, 0].max, POLL_INTERVAL].min : POLL_INTERVAL
    end

    def start_exit_deadline(slot)
      t = exit_timeout
      return unless t

      slot.deadline = monotonic + t
      slot.deadline_kind = :exit
    end

    def exit_timeout
      t = @options.exit_timeout
      t.nil? || t.to_f <= 0 ? nil : t.to_f
    end

    def install_signal_handlers
      @signal_reader, @signal_writer = IO.pipe
      @io_map[@signal_reader] = :signal
      @previous_handlers = {}
      %w[INT TERM CHLD].each do |sig|
        begin
          @previous_handlers[sig] = trap(sig) do
            begin
              @signal_writer.write_nonblock(sig[0])
            rescue StandardError
              nil
            end
          end
        rescue ArgumentError
          nil
        end
      end
    end

    def restore_signal_handlers
      return unless @previous_handlers

      @previous_handlers.each do |sig, handler|
        begin
          trap(sig, handler || "DEFAULT")
        rescue ArgumentError
          nil
        end
      end
      @previous_handlers = nil
    end

    def handle_signals
      return if @signals.empty?

      sigs = @signals
      @signals = +""
      sigs.each_char do |ch|
        next if ch == "C"

        if ch == "T"
          @terminated = true
          kill_all("TERM")
        else
          @interrupts += 1
          if @interrupts == 1
            signal_all("INT") if @own_groups
          else
            kill_all("KILL")
          end
        end
      end
    end

    def kill_all(signal)
      @killing_all = true
      signal_all(signal)
      @slots.each do |slot|
        next if slot.exit_info

        slot.deadline = monotonic + KILL_GRACE
        slot.deadline_kind = :kill
      end
    end

    def signal_slot(slot, sig)
      return if slot.pid.nil? || slot.exit_info

      if self.class.windows?
        Process.kill("KILL", slot.pid)
      elsif slot.pgid && @own_groups && sig != "INT"
        Process.kill(sig, -slot.pgid)
      else
        Process.kill(sig, slot.pid)
      end
    rescue Errno::ESRCH, Errno::EPERM, RangeError
      nil
    end

    def signal_all(sig)
      @slots.each { |slot| signal_slot(slot, sig) }
    end

    def kill_group(pgid, sig)
      return unless pgid && @own_groups

      Process.kill(sig, -pgid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def pick_seed(rspec_options)
      return Integer(@options.seed) if @options.seed

      [@options.order, rspec_options[:order]].each do |order|
        m = /rand(?:om)?:(\d+)/.match(order.to_s)
        return m[1].to_i if m
      end
      rand(0xFFFF)
    end

    def build_job_args(rspec_options)
      args = @options.rspec_args.dup
      @options.requires.each { |r| args.push("--require", r) }
      @options.tags.each { |t| args.push("--tag", t) }
      args.push("--order", @options.random_order? ? "rand:#{@seed}" : @options.order) if @options.order
      args.push("--seed", @seed.to_s) if @options.seed
      if !@options.seed_forced? && rspec_options[:order].to_s =~ /\Arand(?:om)?\z/
        args.push("--seed", @seed.to_s)
      end
      args.push("--fail-fast=#{@options.fail_fast}") if @options.fail_fast
      args.push("--profile", @options.profile.to_s) if @options.profile
      args.push("--only-failures") if @options.only_failures
      @options.formatters.each { |f| args.push("--format", f[:name].to_s) }
      args.push("--require", "turbo_tests/summary_formatter", "--format", SUMMARY_FORMATTER)
      args
    end

    def build_rubyopt
      opt = ENV["RUBYOPT"].to_s
      if defined?(::Bundler) && ENV["BUNDLE_GEMFILE"] && opt !~ %r{bundler/setup}
        opt = "-rbundler/setup #{opt}".strip
      end
      opt.empty? ? nil : opt
    end

    def validate_groups
      groups = @options.groups || @options.workers
      if @options.groups && @options.only_group.empty? && @options.groups > @options.workers.to_i
        raise Error, "cannot run #{@options.groups} groups on #{@options.workers} workers; pass --groups #{@options.workers}"
      end
      return if @options.only_group.empty?

      invalid = @options.only_group.select { |g| g > groups }
      raise Error, "--only-group #{invalid.join(",")} is out of range: there are #{groups} groups" unless invalid.empty?
    end

    def record_runtimes(job, duration, raw_times)
      return if job.files.any? { |f| Files.path_of(f) != f }

      times = {}
      raw_times.each { |k, v| times[RuntimeLog.normalize(k.to_s)] = v.to_f }
      files = job.files.map { |f| RuntimeLog.normalize(f) }.uniq
      filtered = @options.tags.any? || @options.only_failures || @options.rspec_args.any? { |a| a =~ FILTER_ARGS }
      files = files.select { |f| time_key(times, f) } if filtered
      return if files.empty?
      return @runtimes[files.first] = duration if files.size == 1

      shares = files.map { |f| k = time_key(times, f); k ? times[k] : 0.0 }
      total = shares.inject(0.0) { |s, v| s + v }
      files.each_with_index { |f, i| @runtimes[f] = total > 0 ? duration * shares[i] / total : duration / files.size }
    end

    def time_key(times, file)
      return file if times.key?(file)

      times.keys.select { |p| file.end_with?("/#{p}") }.max_by(&:length)
    end

    def exit_status
      return 130 if @interrupts > 0
      return 143 if @terminated

      failed = @worker_errors > 0 || @exit_codes.any? { |c| c != 0 } ||
               @slots.any? { |s| s.hung || s.crashed || (s.summary && (s.summary[:failures].to_i > 0 || s.summary[:errors].to_i > 0)) }
      failed ? [@exit_codes.max || 0, 1].max : 0
    end

    def print_banner(workers, files, env_numbers)
      h = RSpec::Core::Formatters::Helpers
      write_out("#{h.pluralize(workers, "worker")} for #{h.pluralize(files, "spec file")}\n")
      return if workers <= 1 || env_numbers.empty?

      write_out("TEST_ENV_NUMBER: #{env_numbers.map { |n| n.to_s.empty? ? '""' : n.to_s }.join(", ")}\n")
    end

    def print_failed_groups
      @slots.each do |slot|
        failed = slot.hung || slot.crashed ||
                 (slot.summary && (slot.summary[:failures].to_i > 0 || slot.summary[:errors].to_i > 0)) ||
                 (slot.exit_info.respond_to?(:exitstatus) && slot.exit_info.exitstatus.to_i != 0)
        write_out("Group that failed (worker #{slot.id}): #{slot.job.files.join(" ")}\n") if failed
      end
    end

    def write_out(text)
      return if @output_broken

      @out.write(text)
      @out.flush if @out.respond_to?(:flush)
    rescue Errno::EPIPE, IOError
      @output_broken = true
    end

    def print_verbose
      @slots.each { |s| @err.puts "Process #{s.id}: TEST_ENV_NUMBER=#{s.env_number} #{s.command.join(" ")}" }
    end

    def tty?
      $stdin.tty?
    rescue IOError
      false
    end

    def close_io(io)
      io.close if io && !io.closed?
    rescue IOError, SystemCallError
      nil
    end

    def sleep_for(seconds)
      sleep(seconds)
      nil
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
