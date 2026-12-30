# frozen_string_literal: true

require "json"
require "rspec/core"
require "rspec/core/formatters"
require "rspec/core/formatters/base_text_formatter"

require_relative "protocol"

module RSpecExt
  # 1st INT stops after current example; 2nd INT exits immediately.
  def handle_interrupt
    @turbo_tests_interrupts = (@turbo_tests_interrupts || 0) + 1
    @turbo_tests_interrupts > 1 ? exit!(1) : (RSpec.world.wants_to_quit = true)
  end
end

RSpec::Core::Runner.singleton_class.prepend(RSpecExt)

module TurboTests
  WORKER_PREFIX = ENV.delete(Protocol::PREFIX_ENV)
  WORKER_COLOR = ENV.delete("TURBO_TESTS_COLOR") == "1"
  WORKER_LIVE_FUUBAR = ENV.delete("TURBO_TESTS_LIVE_FUUBAR") == "1"
  WORKER_MERGE_PROFILE = ENV.delete("TURBO_TESTS_MERGE_PROFILE") == "1"

  # Tiny worker-side RSpec formatter: emits only one summary row + close row
  # per worker so RSpec's own chosen formatter renders all real output natively.
  class SummaryFormatter
    RSpec::Core::Formatters.register(self, :example_group_started, :example_group_finished, :dump_summary, :close)

    def initialize(output)
      @output = output
      @prefix = WORKER_PREFIX.to_s
      @file_times = Hash.new(0.0)
      @group_starts = {}
    end

    def example_group_started(notification)
      group = notification.group
      return unless group.top_level?

      @group_starts[group] = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def example_group_finished(notification)
      group = notification.group
      started = @group_starts.delete(group)
      return unless started

      path = group.metadata[:file_path]
      return unless path

      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      @file_times[path.to_s] += elapsed if elapsed >= 0.0
    end

    def dump_summary(summary)
      emit(
        type: "summary",
        examples: summary.example_count,
        failures: summary.failure_count,
        pending: summary.pending_count,
        errors: summary.errors_outside_of_examples_count,
        load_time: summary.load_time.to_f,
        file_times: @file_times
      )
    end

    def close(_notification)
      emit(type: "close")
    end

    private

    def emit(row)
      @output.write("#{@prefix}#{Protocol.encode(row)}")
      @output.flush unless @output.sync
    end
  end

  # Collects per-worker RSpec profile data when >1 workers run so the parent prints one merged top-N list.
  class ProfileCollector
    RSpec::Core::Formatters.register(self, :dump_profile)

    def initialize(output)
      @output = output
      @prefix = WORKER_PREFIX.to_s
    end

    def dump_profile(profile)
      limit = profile.number_of_examples.to_i
      bt = RSpec.configuration.backtrace_formatter
      examples = profile.slowest_examples.map do |ex|
        {
          description: ex.full_description,
          run_time: ex.execution_result.run_time.to_f,
          location: bt.backtrace_line(ex.location.to_s.split(/:in [`']block/).first)
        }
      end
      raw_groups = profile.instance_variable_get(:@example_groups) || {}
      groups = []
      raw_groups.each do |group, data|
        count = data[:count].to_i
        next if count <= 0 || !data[:total_time]

        total = data[:total_time].to_f
        groups << {
          description: data[:description].to_s,
          total_time: total,
          count: count,
          average: total / count,
          location: group.location.to_s
        }
      end
      emit(
        type: "profile",
        count: limit,
        duration: profile.duration.to_f,
        total_groups: groups.size,
        examples: examples,
        groups: groups.sort_by { |g| -g[:average] }.first(limit)
      )
    end

    private

    def emit(row)
      @output.write("#{@prefix}#{Protocol.encode(row)}")
      @output.flush unless @output.sync
    end
  end

  # Streams batched ticks and live failures to the parent when running multi-worker Fuubar.
  class LiveFormatter < RSpec::Core::Formatters::BaseTextFormatter
    TICK_INTERVAL = 0.025
    RSpec::Core::Formatters.register(
      self, :start, :example_passed, :example_pending, :example_failed,
      :message, :dump_pending, :dump_failures, :dump_summary, :seed, :close
    )

    def initialize(output)
      super
      @prefix = WORKER_PREFIX.to_s
      @passed = 0
      @pending = 0
      @last_tick = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def start(notification)
      row = {type: "start", count: notification.count.to_i}
      if RSpec.configuration.respond_to?(:fuubar_progress_bar_options)
        opts = {}
        RSpec.configuration.fuubar_progress_bar_options.each do |k, v|
          key = k.respond_to?(:to_sym) ? k.to_sym : nil
          opts[key] = v if key && (v.is_a?(String) || v.is_a?(Numeric) || v == true || v == false)
        end
        row[:bar_options] = opts unless opts.empty?
      end
      emit(row)
    end

    def example_passed(_notification)
      @passed += 1
      maybe_flush
    end

    def example_pending(_notification)
      @pending += 1
      maybe_flush
    end

    def example_failed(notification)
      flush_ticks
      emit(type: "failed", text: notification.fully_formatted(1))
    end

    def message(notification)
      flush_ticks
      emit(type: "message", text: notification.message.to_s)
    end

    def dump_failures(_notification); end

    def dump_summary(summary)
      flush_ticks
      return if summary.failed_examples.empty?

      rerun = summary.colorized_rerun_commands.sub(/\A\nFailed examples:\n\n/, "")
      emit(type: "rerun", text: rerun) unless rerun.empty?
    end

    def dump_pending(notification)
      flush_ticks
      cfg = RSpec.configuration
      return if cfg.respond_to?(:fuubar_output_pending_results) && !cfg.fuubar_output_pending_results
      return if cfg.respond_to?(:pending_failure_output) && cfg.pending_failure_output == :skip
      return if notification.pending_examples.empty?

      emit(type: "pending", items: notification.pending_notifications.map { |n| n.fully_formatted(1) })
    end

    def seed(notification)
      emit(type: "seed", text: notification.fully_formatted) if notification.seed_used?
    end

    def close(_notification)
      flush_ticks
    end

    private

    def maybe_flush
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      flush_ticks(now) if now - @last_tick >= TICK_INTERVAL
    end

    def flush_ticks(now = Process.clock_gettime(Process::CLOCK_MONOTONIC))
      return if @passed == 0 && @pending == 0

      emit(type: "tick", passed: @passed, pending: @pending)
      @passed = 0
      @pending = 0
      @last_tick = now
    end

    def emit(row)
      output.write("#{@prefix}#{Protocol.encode(row)}")
      output.flush unless output.respond_to?(:sync) && output.sync
    end
  end
end

module TurboTests
  module LiveLoaderExt
    def add(formatter_to_use, *paths)
      stdout_target = paths.empty? || paths == ["-"] || paths == [$stdout] ||
                      paths == [RSpec.configuration.__send__(:output_wrapper)]
      if stdout_target && formatter_to_use.to_s =~ /\A(?:::)?Fuubar\z/
        formatter_to_use = TurboTests::LiveFormatter
      end
      super(formatter_to_use, *paths)
    end
  end
end

if TurboTests::WORKER_PREFIX
  if TurboTests::WORKER_COLOR
    if RSpec.configuration.respond_to?(:color_mode=)
      RSpec.configuration.color_mode = :on
    else
      RSpec.configuration.tty = true
      RSpec.configuration.color = true
    end
  end
  if TurboTests::WORKER_LIVE_FUUBAR
    begin
      require "fuubar" unless defined?(::Fuubar)
    rescue LoadError
      nil
    end
    RSpec::Core::Formatters::Loader.prepend(TurboTests::LiveLoaderExt)
  end
  # Added here, not with --format: SPEC_OPTS formatters replace --format ones.
  RSpec.configuration.add_formatter(TurboTests::SummaryFormatter)
  RSpec.configuration.add_formatter(TurboTests::ProfileCollector) if TurboTests::WORKER_MERGE_PROFILE
end
