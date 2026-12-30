# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "securerandom"
require "shellwords"
require "tmpdir"

module TurboTests
  # Single-pool parallel runner: spawns one `rspec` process per static group
  # running RSpec's real formatter + SummaryFormatter, aggregates native
  # summary counts in the parent, and bounds shutdown with --exit-timeout.
  class Runner
    LIB = File.expand_path("..", __dir__)
    POLL_INTERVAL = 0.05
    DRAIN_GRACE = 1.0
    TERM_GRACE = 5.0
    KILL_GRACE = 5.0
    FILTER_ARGS = /\A(?:-e|--example|-t|--tag|--only-failures|--next-failure)(?:=|\z)/.freeze

    Slot = Struct.new(
      :id, :job, :pid, :pgid, :io, :buffer, :reader, :env_number, :command,
      :started_at, :rspec_closed, :exit_info, :exit_finalized, :deadline, :deadline_kind,
      :drain_deadline, :hung, :crashed, :summary, :profile, :live_started, :output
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
    end

    def run
      @rspec_options = Files.rspec_options(@options.rspec_args)
      entries = Files.resolve(@options)
      @seed = pick_seed(@rspec_options)
      @cli_formatters = !@options.formatters.empty?
      # A formatter from .rspec_parallel, .rspec or SPEC_OPTS replaces the default one.
      @options.formatters = [{name: "progress", outputs: ["-"]}] if !@cli_formatters && !@rspec_options[:formatters]
      @job_args = build_job_args(@rspec_options)
      validate_groups

      runtimes = RuntimeLog.load(RuntimeLog.candidates(@options))
      scheduler = Scheduler.new(entries, runtimes, workers: @options.workers, groups: @options.groups,
                                only_group: @options.only_group, group_by: @options.group_by)
      jobs = scheduler.jobs
      @stream_direct = jobs.size == 1
      setup_live_fuubar(jobs.size)
      @parts_dir = Dir.mktmpdir("turbo_tests") if reports.any?(&:last)

      first = @options.first_env_number
      env_numbers = (1..jobs.size).map { |i| i == 1 ? first : i.to_s }
      print_banner(jobs.size, scheduler.entries_count, env_numbers)

      if jobs.empty?
        write_out("\nFinished in 0.0 seconds\n0 examples, 0 failures\n")
        write_empty_reports
        return 0
      end

      status = execute_jobs(jobs, env_numbers)
      print_aggregated_output unless @stream_direct
      write_reports
      print_failed_groups if @options.print_failed_group
      RuntimeLog.save(RuntimeLog.save_path(@options), @runtimes) unless @options.record_runtime == false || @runtimes.empty?
      status
    ensure
      FileUtils.rm_rf(@parts_dir) if @parts_dir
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
        env["TURBO_TESTS_MERGE_PROFILE"] = "1" unless @stream_direct
        env["TURBO_TESTS_LIVE_FUUBAR"] = "1" if @live_fuubar
        env["TURBO_TESTS_COLOR"] = "1" if @live_fuubar && color_enabled?
        env["SPEC_OPTS"] = strip_spec_opts_formatters(ENV["SPEC_OPTS"]) if @cli_formatters && ENV["SPEC_OPTS"]
        command = base_cmd + @job_args + formatter_args(id) + job.files
        command = ["nice"] + command if @options.nice && !self.class.windows?
        spawn_opts = {in: File::NULL, out: out_w, err: :err}
        spawn_opts[:pgroup] = true if @own_groups

        slot = Slot.new(id, job, nil, nil, out_r, Protocol::LineBuffer.new, Protocol::Reader.new(prefix),
                        env_num, command, monotonic, false, nil, false, nil, nil, nil, false, false, nil, nil, false, "".b)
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
          @live_fuubar.worker_exited(slot) if @live_fuubar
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
      when "profile"
        slot.profile = row
      when "close"
        slot.rspec_closed = true
        start_exit_deadline(slot) unless slot.exit_info
      else
        @live_fuubar.handle_row(slot, row) if @live_fuubar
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
      @live_fuubar.worker_exited(slot) if @live_fuubar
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
      pending_block = @live_fuubar ? @live_fuubar.finish : ""
      buf = +""
      @slots.each do |slot|
        next if slot.output.empty?

        text = slot.output.dup.force_encoding(Encoding::UTF_8).scrub
        buf << text
        buf << "\n" unless text.end_with?("\n")
      end
      buf << pending_block
      buf << merged_profile
      buf << totals
      if @live_fuubar
        buf << @live_fuubar.rerun_footer
        buf << @live_fuubar.seed_footer
      end

      write_out(buf)
    end

    def totals
      examples, failures, pending, errors = %i[examples failures pending errors].map do |key|
        @slots.inject(0) { |sum, slot| sum + (slot.summary ? slot.summary[key].to_i : 0) }
      end
      elapsed = (RSpec::Core::Time.now - @options.start_time).to_f
      h = RSpec::Core::Formatters::Helpers

      line = +"#{h.pluralize(examples, "example")}, #{h.pluralize(failures, "failure")}"
      line << ", #{pending} pending" if pending > 0
      line << ", #{h.pluralize(errors, "error")} occurred outside of examples" if errors > 0
      line << ", #{h.pluralize(@worker_errors, "worker error")}" if @worker_errors > 0
      "\nFinished in #{h.format_duration(elapsed)}\n#{line}\n"
    end

    # One [formatter, path] per output; path is nil for $stdout.
    def reports
      @reports ||= @options.formatters.flat_map do |f|
        f[:outputs].uniq.map { |out| [f[:name].to_s, (out unless out == "-")] }
      end
    end

    # Workers write each report to their own part file.
    def formatter_args(id)
      reports.each_with_index.flat_map do |(name, path), i|
        if path
          ["--format", name, "--out", part_path(id, i)]
        elsif @live_fuubar && LiveFuubar.match?(name)
          ["--format", "TurboTests::LiveFormatter"]
        else
          ["--format", name]
        end
      end
    end

    def setup_live_fuubar(job_count)
      return if @stream_direct || job_count <= 1

      stdout_fmts = if @cli_formatters
        reports.select { |_, path| path.nil? }.map(&:first)
      else
        Array(@rspec_options[:formatters]).select { |_, out| out.nil? || out == "-" }.map(&:first)
      end
      return unless stdout_fmts.any? && stdout_fmts.all? { |name| LiveFuubar.match?(name) }

      @live_fuubar = LiveFuubar.new(@out, job_count, @rspec_options)
    end

    def merged_profile
      profiles = @slots.map(&:profile).compact
      return "" if profiles.empty? || stdout_json_only?
      # Mute profile if any finished worker muted its own profile (e.g. --fail-fast in CLI, .rspec, or spec_helper).
      return "" if @slots.any? { |s| s.summary && !s.profile }

      Reports.format_profile(profiles, bold: color_enabled?)
    end

    def stdout_json_only?
      stdout_fmts = if @cli_formatters
        reports.select { |_, path| path.nil? }.map(&:first)
      else
        Array(@rspec_options[:formatters]).select { |_, out| out.nil? || out == "-" }.map(&:first)
      end
      !stdout_fmts.empty? && stdout_fmts.all? { |n| %w[json j].include?(n.to_s) }
    end

    def color_enabled?
      mode = @rspec_options[:color_mode]
      return true if mode == :on
      return false if mode == :off
      return @rspec_options[:color] ? true : false if @rspec_options.key?(:color) && !mode

      out_tty? || !@rspec_options[:tty].nil? && @rspec_options[:tty]
    end

    def out_tty?
      @out.respond_to?(:tty?) && @out.tty? ? true : false
    rescue IOError
      false
    end

    def part_path(id, index)
      File.join(@parts_dir, "#{index}.#{id}")
    end

    def write_empty_reports
      reports.each do |name, path|
        next unless path

        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, Reports.empty(name))
      end
    end

    def write_reports
      reports.each_with_index do |(_, path), i|
        next unless path

        parts = @slots.map { |slot| part_path(slot.id, i) }.select { |part| File.file?(part) }
        if parts.empty?
          FileUtils.rm_f(path)
          next
        end

        raw_parts = parts.map { |part| File.binread(part).force_encoding("UTF-8") }
        collected = @slots.any? { |s| s.summary && !s.profile } ? [] : @slots.map(&:profile).compact
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, Reports.merge(raw_parts, totals, collected))
      end
    end

    def strip_spec_opts_formatters(spec_opts)
      tokens = self.class.windows? ? spec_opts.to_s.split : Shellwords.split(spec_opts.to_s)
      kept = []
      skip_next = false
      tokens.each do |tok|
        if skip_next
          skip_next = false
        elsif %w[-f --format -o --out].include?(tok)
          skip_next = true
        elsif !tok.start_with?("--format=", "--out=")
          kept << tok
        end
      end
      self.class.windows? ? kept.join(" ") : Shellwords.join(kept)
    rescue ArgumentError
      spec_opts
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
      args.push("--require", "turbo_tests/summary_formatter")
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

      measured = files.map { |f| k = time_key(times, f); k ? times[k] : nil }
      if measured.any?
        files.each_with_index { |f, i| @runtimes[f] = measured[i] || 0.0 }
      else
        per_file = duration / files.size
        files.each { |f| @runtimes[f] = per_file }
      end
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
