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
  # Worker-side RSpec formatter streaming UTF-8 JSON rows to the parent.
  class JsonRowsFormatter
    RSpec::Core::Formatters.register(
      self, :start, :close, :example_passed, :example_pending, :example_failed,
      :example_group_started, :example_group_finished, :message, :seed
    )

    MAX_CAUSE_DEPTH = 32
    PASSED_EXECUTION_RESULT = {
      :status => "passed", :example_skipped? => false, :pending_message => nil,
      :pending_fixed? => false, :exception => nil, :pending_exception => nil
    }.freeze
    EMPTY_METADATA = {shared_group_inclusion_backtrace: [].freeze, extra_failure_lines: nil}.freeze

    attr_reader :output

    def initialize(output)
      @output = output
      @writer = Protocol::Writer.new(output, ENV[Protocol::PREFIX_ENV])
      @group_json = {}
    end

    def start(notification)
      @group_json = {}
      @writer.write_buffered(type: :load_summary, summary: {count: notification.count, load_time: safe_float(notification.load_time)})
    end

    def example_group_started(notification)
      group = notification.group
      json = group_to_json(group)
      @group_json[group] = json if group.respond_to?(:top_level?) && group.top_level?
      @writer.write_buffered(type: :group_started, group: json)
    end

    def example_group_finished(notification)
      group = notification.group
      @writer.write_buffered(type: :group_finished, group: @group_json[group] || group_to_json(group))
    end

    def example_passed(notification)
      @writer.write_buffered(type: :example_passed, example: example_to_json(notification.example, passed: true))
    end

    def example_pending(notification)
      @writer.write(type: :example_pending, example: example_to_json(notification.example))
    end

    def example_failed(notification)
      @writer.write(type: :example_failed, example: example_to_json(notification.example))
    end

    def message(notification)
      @writer.write(type: :message, message: safe_str(notification.message))
    end

    def seed(notification)
      @writer.write(type: :seed, seed: notification.seed, seed_used: notification.seed_used? ? true : false)
    end

    def close(_notification)
      @writer.write(type: :close)
    end

    def self.utf8(string)
      enc = string.encoding
      return string if (enc == Encoding::UTF_8 || enc == Encoding::US_ASCII) && string.valid_encoding?

      copy = String.new(string)
      if enc == Encoding::UTF_8 || enc == Encoding::BINARY || enc == Encoding::US_ASCII
        copy.force_encoding(Encoding::UTF_8)
        copy.valid_encoding? ? copy : copy.scrub
      else
        copy.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end
    rescue EncodingError
      String.new(string).force_encoding(Encoding::UTF_8).scrub
    end

    private

    def example_to_json(example, passed: false)
      meta = example.metadata
      result = example.execution_result
      exec_json = if passed && !result.example_skipped? && result.pending_message.nil? &&
                     !result.pending_fixed? && result.exception.nil? && result.pending_exception.nil?
        PASSED_EXECUTION_RESULT
      else
        execution_result_to_json(result)
      end

      frames = meta[:shared_group_inclusion_backtrace]
      extra = meta[:extra_failure_lines]
      meta_json = if (frames.nil? || frames.empty?) && extra.nil?
        EMPTY_METADATA
      else
        {
          shared_group_inclusion_backtrace: Array(frames).map { |f|
            {shared_group_name: safe_str(f.shared_group_name), inclusion_location: safe_str(f.inclusion_location)}
          },
          extra_failure_lines: extra.nil? ? nil : Array(extra).map { |l| safe_str(l) }
        }
      end

      top = example.example_group
      top = top.parent_groups.last if top.respond_to?(:parent_groups)
      {
        id: safe_str(example.id), description: safe_str(example.description),
        full_description: safe_str(example.full_description), location: safe_str(example.location),
        location_rerun_argument: safe_str(example.location_rerun_argument),
        file_path: safe_str(meta[:file_path]), line_number: meta[:line_number],
        run_time: safe_float(result.run_time), execution_result: exec_json,
        metadata: meta_json, top_level_group: @group_json[top] || group_to_json(top)
      }
    end

    def execution_result_to_json(result)
      {
        :status => result.status.to_s,
        :example_skipped? => result.example_skipped? ? true : false,
        :pending_message => safe_str(result.pending_message),
        :pending_fixed? => result.pending_fixed? ? true : false,
        :exception => exception_to_json(result.exception),
        :pending_exception => exception_to_json(result.pending_exception)
      }
    end

    def exception_to_json(exc, depth = 0)
      return nil unless exc

      cause = exc.respond_to?(:cause) ? exc.cause : nil
      cause = nil if cause.equal?(exc) || depth >= MAX_CAUSE_DEPTH
      msg = begin; exc.message.to_s; rescue StandardError => e; "A #{exc.class} whose #message raises #{e.class}"; end
      {
        class_name: safe_str(exc.class.name), message: safe_str(msg),
        backtrace: exc.backtrace.is_a?(Array) ? exc.backtrace.map { |l| safe_str(l) } : nil,
        cause: exception_to_json(cause, depth + 1)
      }
    end

    def group_to_json(group)
      meta = group.metadata
      {description: safe_str(group.description), location: safe_str(meta[:location]),
       file_path: safe_str(meta[:file_path]), line_number: meta[:line_number]}
    end

    def safe_str(value)
      return nil if value.nil?
      return self.class.utf8(value) if value.is_a?(String)

      self.class.utf8(value.to_s)
    rescue StandardError
      "#<#{value.class}>"
    end

    def safe_float(value)
      return nil if value.nil?
      return value if value.is_a?(Float) && value.finite?
      return value if value.is_a?(Integer)

      f = value.to_f
      f.finite? ? f : nil
    end
  end
end
