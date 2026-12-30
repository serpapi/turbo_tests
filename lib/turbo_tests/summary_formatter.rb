# frozen_string_literal: true

require "json"
require "rspec/core"
require "rspec/core/formatters"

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
  # Tiny worker-side RSpec formatter: emits only one summary row + close row
  # per worker so RSpec's own chosen formatter renders all real output natively.
  class SummaryFormatter
    RSpec::Core::Formatters.register(self, :example_group_started, :example_group_finished, :dump_summary, :close)

    def initialize(output)
      @output = output
      @prefix = ENV[Protocol::PREFIX_ENV].to_s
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
end

# Added here, not with --format: SPEC_OPTS formatters replace --format ones.
RSpec.configuration.add_formatter(TurboTests::SummaryFormatter) if ENV[TurboTests::Protocol::PREFIX_ENV]
