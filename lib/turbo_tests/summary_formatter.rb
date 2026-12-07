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
    RSpec::Core::Formatters.register(self, :example_passed, :example_failed, :example_pending, :dump_summary, :close)

    def initialize(output)
      @output = output
      @prefix = ENV[Protocol::PREFIX_ENV].to_s
      @file_times = Hash.new(0.0)
    end

    def example_passed(notification)
      record_time(notification.example)
    end

    def example_failed(notification)
      record_time(notification.example)
    end

    def example_pending(notification)
      record_time(notification.example)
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

    def record_time(example)
      path = example.metadata[:file_path]
      rt = example.execution_result.run_time
      @file_times[path.to_s] += rt.to_f if path && rt.is_a?(Numeric)
    end

    def emit(row)
      @output.write("#{@prefix}#{Protocol.encode(row)}")
      @output.flush unless @output.sync
    end
  end
end
