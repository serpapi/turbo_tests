# frozen_string_literal: true

require "rspec/core"

module TurboTests
  # Lightweight stand-ins rebuilt in the parent for RSpec::Core::Reporter.
  class FakeException < StandardError
    MAX_CAUSE_DEPTH = 32
    @classes = {}

    class << self
      def from_obj(obj, depth = 0)
        return nil unless obj.is_a?(Hash)

        cause = depth < MAX_CAUSE_DEPTH ? from_obj(obj[:cause], depth + 1) : nil
        class_for(obj[:class_name].to_s).new(obj[:message], obj[:backtrace], cause)
      end

      def class_for(class_name)
        @classes[class_name] ||= begin
          klass = Class.new(FakeException)
          %i[name to_s inspect].each { |m| klass.define_singleton_method(m) { class_name } }
          klass
        end
      end
    end

    attr_reader :backtrace, :cause

    def initialize(message, backtrace, cause)
      @fake_message = message.to_s
      @backtrace = backtrace.is_a?(Array) ? backtrace.map(&:to_s) : nil
      @cause = cause
      super(@fake_message)
    end

    def inspect
      "#<#{self.class.name}: #{@fake_message}>"
    end
  end

  class FakeExecutionResult
    attr_reader :status, :pending_message, :exception, :pending_exception, :run_time

    def self.from_obj(obj, run_time = nil)
      obj ||= {}
      exc = obj[:exception]
      pexc = obj[:pending_exception]
      new(
        status: obj[:status] && obj[:status].to_sym,
        example_skipped: obj[:example_skipped?],
        pending_message: obj[:pending_message],
        pending_fixed: obj[:pending_fixed?],
        exception: exc ? FakeException.from_obj(exc) : nil,
        pending_exception: pexc ? FakeException.from_obj(pexc) : nil,
        run_time: run_time
      )
    end

    def initialize(status:, example_skipped: false, pending_message: nil, pending_fixed: false,
                   exception: nil, pending_exception: nil, run_time: nil)
      @status = status
      @example_skipped = example_skipped ? true : false
      @pending_message = pending_message
      @pending_fixed = pending_fixed ? true : false
      @exception = exception
      @pending_exception = pending_exception
      @run_time = run_time
    end

    def example_skipped?; @example_skipped; end
    def pending_fixed?; @pending_fixed; end
    alias pending_fixed pending_fixed?
    def started_at; nil; end
    def finished_at; nil; end
  end

  class FakeExampleGroup
    attr_reader :description, :location, :file_path, :line_number

    def self.from_obj(obj)
      obj ||= {}
      loc = obj[:location]
      new(
        description: obj[:description].to_s,
        location: loc,
        file_path: obj[:file_path] || (loc && loc.to_s.sub(/:\d+\z/, "")),
        line_number: obj[:line_number]
      )
    end

    def initialize(description:, location: nil, file_path: nil, line_number: nil)
      @description = description
      @location = location
      @file_path = file_path
      @line_number = line_number
    end

    NON_EMPTY = [true].freeze
    def descendant_filtered_examples; NON_EMPTY; end
    def parent_groups; [self]; end
    def top_level?; true; end
    def top_level_description; description; end
    def to_s; description; end
    alias inspect to_s

    def metadata
      @metadata ||= {
        description: description, full_description: description,
        location: location, file_path: file_path, line_number: line_number
      }
    end
  end

  class FakeExample
    EMPTY_FRAMES = [].freeze

    attr_reader :id, :description, :full_description, :location, :location_rerun_argument,
                :file_path, :line_number, :run_time, :execution_result, :example_group

    def self.from_obj(obj)
      run_time = obj[:run_time]
      execution_result = FakeExecutionResult.from_obj(obj[:execution_result], run_time)
      group = FakeExampleGroup.from_obj(obj[:top_level_group] || {description: "", file_path: obj[:file_path]})
      new(
        id: obj[:id], description: obj[:description], full_description: obj[:full_description],
        location: obj[:location], location_rerun_argument: obj[:location_rerun_argument] || obj[:location],
        file_path: obj[:file_path], line_number: obj[:line_number], run_time: run_time,
        execution_result: execution_result, raw_metadata: obj[:metadata], example_group: group
      )
    end

    def self.inclusion_frames(frames)
      return EMPTY_FRAMES if frames.nil? || frames.empty?

      Array(frames).map do |f|
        RSpec::Core::SharedExampleGroupInclusionStackFrame.new(f[:shared_group_name], f[:inclusion_location])
      end
    end

    def initialize(id:, description:, full_description:, location:, location_rerun_argument:,
                   file_path:, line_number:, run_time:, execution_result:, example_group:, raw_metadata: nil)
      @id = id
      @description = description.to_s
      @full_description = full_description.to_s
      @location = location
      @location_rerun_argument = location_rerun_argument
      @file_path = file_path
      @line_number = line_number
      @run_time = run_time
      @execution_result = execution_result
      @raw_metadata = raw_metadata
      @example_group = example_group
    end

    def metadata
      @metadata ||= begin
        raw = @raw_metadata || {}
        {
          id: @id, description: @description, full_description: @full_description,
          location: @location, file_path: @file_path, line_number: @line_number,
          execution_result: @execution_result, example_group: @example_group.metadata,
          shared_group_inclusion_backtrace: self.class.inclusion_frames(raw[:shared_group_inclusion_backtrace]),
          extra_failure_lines: raw[:extra_failure_lines]
        }
      end
    end

    def exception; execution_result.exception; end
    def pending?; execution_result.status == :pending; end
    def skipped?; execution_result.example_skipped?; end
    def rerun_argument; location_rerun_argument; end
    def notification; RSpec::Core::Notifications::ExampleNotification.for(self); end
  end
end
