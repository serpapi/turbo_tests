# frozen_string_literal: true

require "json"
require "rspec/core"
require "rspec/core/formatters"
require "rspec/core/notifications"

require_relative "protocol"

module RSpecExt
  # First interrupt: let RSpec stop after the current example and report.
  # Second interrupt: exit immediately. RSpec's own version keys the hard exit
  # on `wants_to_quit`, which is also set by `fail_fast` and load errors, so a
  # single INT after those would skip after(:suite) and at_exit handlers.
  def handle_interrupt
    @turbo_tests_interrupts = (@turbo_tests_interrupts || 0) + 1
    if @turbo_tests_interrupts > 1
      exit!(1)
    else
      RSpec.world.wants_to_quit = true
    end
  end
end

RSpec::Core::Runner.singleton_class.prepend(RSpecExt)

module TurboTests
  # The RSpec formatter every worker runs: turns RSpec notifications into JSON
  # rows (see TurboTests::Protocol) that the parent replays into the user's
  # formatters. Rows are built from plain Hash/Array/String/Numeric/true/false/nil
  # values only and every string is valid UTF-8, so JSON.generate never raises
  # on binary spec output and ActiveSupport's #to_json overrides never apply.
  class JsonRowsFormatter
    RSpec::Core::Formatters.register(
      self,
      :start,
      :close,
      :example_started,
      :example_failed,
      :example_passed,
      :example_pending,
      :example_group_started,
      :example_group_finished,
      :message,
      :deprecation,
      :deprecation_summary,
      :dump_profile,
      :seed
    )

    MAX_CAUSE_DEPTH = 32
    MAX_NESTING = 64
    OWN_FRAMES = "#{File.expand_path("..", __dir__)}/turbo_tests/"
    BOOTSTRAP_FRAME = /\A-e:\d+:in /.freeze
    PASSED_EXECUTION_RESULT = {
      :status => "passed",
      :example_skipped? => false,
      :pending_message => nil,
      :pending_fixed? => false,
      :exception => nil,
      :pending_exception => nil
    }.freeze
    EMPTY_METADATA = {
      shared_group_inclusion_backtrace: [].freeze,
      extra_failure_lines: nil
    }.freeze

    attr_reader :output

    def initialize(output)
      @output = output
      @writer = TurboTests::Protocol.default_writer(output)
      @groups = {}
    end

    def start(notification)
      @groups = {}
      @writer.write_buffered(
        type: :load_summary,
        summary: {
          count: notification.count,
          load_time: safe_float(notification.load_time)
        }
      )
    end

    def example_group_started(notification)
      group = notification.group
      json = group_to_json(group)
      if top_level?(group)
        @groups[group] = {
          start: RSpec::Core::Time.now,
          count: 0,
          description: group.description,
          location: group.metadata[:location],
          json: json
        }
      end

      @writer.write_buffered(
        type: :group_started,
        group: json
      )
    end

    def example_group_finished(notification)
      group = notification.group
      stats = @groups[group]
      stats[:total_time] = RSpec::Core::Time.now - stats[:start] if stats

      @writer.write_buffered(
        type: :group_finished,
        group: (stats && stats[:json]) || group_to_json(group)
      )
    end

    def example_started(notification)
      stats = @groups[top_level_group_of(notification.example)]
      stats[:count] += 1 if stats
    end

    def example_passed(notification)
      @writer.write_buffered(
        type: :example_passed,
        example: example_to_json(notification.example, passed: true)
      )
    end

    def example_pending(notification)
      @writer.write(
        type: :example_pending,
        example: example_to_json(notification.example)
      )
    end

    def example_failed(notification)
      @writer.write(
        type: :example_failed,
        example: example_to_json(notification.example)
      )
    end

    def message(notification)
      output_row(
        type: :message,
        message: notification.message
      )
    end

    def deprecation(notification)
      output_row(
        type: :deprecation,
        message: notification.message,
        deprecated: notification.deprecated,
        replacement: notification.replacement,
        call_site: notification.call_site
      )
    end

    def deprecation_summary(_notification)
      output_row(type: :deprecation_summary)
    end

    # Sends this job's top N examples and top N (at least 2) top-level groups,
    # ranked like RSpec::Core::Notifications::ProfileNotification does. The
    # parent merges them into one global top N, which is exact because the
    # global top N is a subset of the union of per-job top N lists.
    def dump_profile(profile)
      number_of_examples = profile.number_of_examples.to_i

      groups = @groups.values.select { |stats| stats[:total_time] && stats[:count] > 0 }
      groups = groups.sort_by { |stats| -(stats[:total_time].to_f / stats[:count]) }
      groups = groups.first([number_of_examples, 2].max)

      output_row(
        type: :dump_profile,
        slowest_examples: profile.slowest_examples.map { |example| profile_example_to_json(example) },
        slowest_groups: groups.map { |stats| profile_group_to_json(stats) },
        duration: profile.duration,
        number_of_examples: number_of_examples
      )
    end

    def seed(notification)
      @writer.write(
        type: :seed,
        seed: notification.seed,
        seed_used: notification.seed_used? ? true : false
      )
    end

    def close(_notification)
      @writer.write(type: :close)
    end

    # Deep-copies a row into JSON-safe core types with valid UTF-8 strings.
    def self.sanitize(value, depth = 0)
      return safe_string(value) if depth > MAX_NESTING

      case value
      when Hash
        result = {}
        value.each do |key, item|
          result[key.is_a?(Symbol) ? key : safe_string(key)] = sanitize(item, depth + 1)
        end
        result
      when Array
        value.map { |item| sanitize(item, depth + 1) }
      when String, Symbol
        utf8(value.to_s)
      when Integer, true, false, nil
        value
      when Float
        value.finite? ? value : nil
      when Numeric
        float = value.to_f
        float.finite? ? float : nil
      else
        safe_string(value)
      end
    end

    # The worker loop's own frames sit below RSpec's runner frames and have no
    # counterpart in a serial rspec run; frames above them are kept.
    def self.without_worker_frames(backtrace)
      return backtrace unless backtrace.is_a?(Array)

      runner = backtrace.index { |line| RSpec::CallerFilter::LIB_REGEX =~ line.to_s }
      return backtrace unless runner

      backtrace[0..runner] + backtrace[(runner + 1)..-1].reject do |line|
        line = line.to_s
        line.start_with?(OWN_FRAMES) || BOOTSTRAP_FRAME =~ line
      end
    end

    def self.utf8(string)
      encoding = string.encoding
      if (encoding == Encoding::UTF_8 || encoding == Encoding::US_ASCII) && string.valid_encoding?
        return string
      end

      copy = String.new(string)
      if encoding == Encoding::UTF_8 || encoding == Encoding::BINARY || encoding == Encoding::US_ASCII
        copy.force_encoding(Encoding::UTF_8)
        copy.valid_encoding? ? copy : copy.scrub
      else
        copy.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end
    rescue EncodingError
      String.new(string).force_encoding(Encoding::UTF_8).scrub
    end

    def self.safe_string(value)
      string = value.to_s
      utf8(string.is_a?(String) ? string : "#<#{value.class}>")
    rescue StandardError
      "#<#{value.class.name}>"
    end

    private

    def top_level?(group)
      group.respond_to?(:top_level?) ? group.top_level? : true
    end

    def top_level_group_of(example)
      group = example.example_group
      group.respond_to?(:parent_groups) ? group.parent_groups.last : group
    end

    def exception_to_json(exception, depth = 0)
      return nil unless exception

      cause = exception.respond_to?(:cause) ? exception.cause : nil
      cause = nil if cause.equal?(exception) || depth >= MAX_CAUSE_DEPTH
      backtrace = self.class.without_worker_frames(exception.backtrace)
      backtrace = backtrace.map { |line| self.class.safe_string(line) } if backtrace.is_a?(Array)

      {
        class_name: self.class.utf8(exception.class.name.to_s),
        message: self.class.utf8(exception_message(exception)),
        backtrace: backtrace,
        cause: exception_to_json(cause, depth + 1)
      }
    end

    def exception_message(exception)
      exception.message.to_s
    rescue StandardError => e
      "A #{exception.class} for which `exception.message.to_s` raises #{e.class}."
    end

    def execution_result_to_json(result)
      pending_msg = result.pending_message
      {
        :status => result.status.to_s,
        :example_skipped? => result.example_skipped? ? true : false,
        :pending_message => pending_msg.nil? ? nil : self.class.safe_string(pending_msg),
        :pending_fixed? => result.pending_fixed? ? true : false,
        :exception => exception_to_json(result.exception),
        :pending_exception => exception_to_json(result.pending_exception)
      }
    end

    def stack_frame_to_json(frame)
      {
        shared_group_name: self.class.safe_string(frame.shared_group_name),
        inclusion_location: self.class.safe_string(frame.inclusion_location)
      }
    end

    def example_to_json(example, passed: false)
      metadata = example.metadata
      result = example.execution_result
      exec_json = if passed && !result.example_skipped? && result.pending_message.nil? &&
                     !result.pending_fixed? && result.exception.nil? && result.pending_exception.nil?
        PASSED_EXECUTION_RESULT
      else
        execution_result_to_json(result)
      end

      frames = metadata[:shared_group_inclusion_backtrace]
      extra = metadata[:extra_failure_lines]
      meta_json = if (frames.nil? || frames.empty?) && extra.nil?
        EMPTY_METADATA
      else
        {
          shared_group_inclusion_backtrace: Array(frames).map { |frame| stack_frame_to_json(frame) },
          extra_failure_lines: extra.nil? ? nil : self.class.sanitize(extra)
        }
      end

      {
        id: safe_str_or_nil(example.id),
        description: safe_str_or_nil(example.description),
        full_description: safe_str_or_nil(example.full_description),
        location: safe_str_or_nil(example.location),
        location_rerun_argument: safe_str_or_nil(example.location_rerun_argument),
        file_path: safe_str_or_nil(metadata[:file_path]),
        line_number: metadata[:line_number],
        run_time: safe_float(result.run_time),
        execution_result: exec_json,
        metadata: meta_json,
        top_level_group: top_level_group_json(example)
      }
    end

    def group_to_json(group)
      metadata = group.metadata

      {
        description: safe_str_or_nil(group.description),
        location: safe_str_or_nil(metadata[:location]),
        file_path: safe_str_or_nil(metadata[:file_path]),
        line_number: metadata[:line_number]
      }
    end

    def top_level_group_json(example)
      group = top_level_group_of(example)
      stats = @groups[group]
      (stats && stats[:json]) || group_to_json(group)
    end

    def safe_str_or_nil(value)
      return nil if value.nil?
      return self.class.utf8(value) if value.is_a?(String)

      self.class.safe_string(value)
    end

    def safe_float(value)
      return nil if value.nil?
      return value if value.is_a?(Float) && value.finite?
      return value if value.is_a?(Integer)

      float = value.to_f
      float.finite? ? float : nil
    end

    def profile_example_to_json(example)
      {
        id: example.id,
        description: example.description,
        full_description: example.full_description,
        location: example.location,
        run_time: example.execution_result.run_time
      }
    end

    def profile_group_to_json(stats)
      {
        location: stats[:location],
        description: stats[:description],
        total_time: stats[:total_time],
        count: stats[:count]
      }
    end

    def output_row(row)
      @writer.write(self.class.sanitize(row))
    end
  end
end
