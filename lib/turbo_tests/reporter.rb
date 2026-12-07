# frozen_string_literal: true

require "fileutils"
require "set"
require "rspec/core"

require_relative "fake_example"

module TurboTests
  # Thin adapter delegating formatting, summaries, custom formatters, and
  # output lifecycle directly to RSpec::Core::Reporter + Formatters::Loader.
  class Reporter
    NO_EXAMPLES_FOUND = "No examples found."
    ALL_FILTERED_OUT = "\nAll examples were filtered out"
    RUN_OPTIONS = /\A\s*Run options:/.freeze
    ERROR_OUTSIDE = /\A\s*(?:An error occurred |While loading .* an `exit` \/ `raise SystemExit` occurred)/m.freeze

    attr_reader :worker_errors, :errors_outside_of_examples_count

    def self.from_config(formatter_config, start_time, seed, seed_used, out: $stdout, err: $stderr, profile: nil)
      new(formatter_config, start_time, seed, seed_used, out: out, err: err, profile: profile)
    end

    def initialize(formatter_config, start_time, seed, seed_used, out: $stdout, err: $stderr, profile: nil)
      @out = out
      @err = err
      @start_time = start_time
      @seed = seed
      @seed_used = seed_used ? true : false
      @worker_errors = 0
      @errors_outside_of_examples_count = 0
      @failed_workers = Set.new
      @announcements = Set.new
      @registered_spec_files = Set.new
      @reported_seeds = []
      @workers_used_seed = false
      @opened_files = []

      @config = RSpec::Core::Configuration.new
      @config.output_stream = out
      @config.error_stream = err
      @config.profile_examples = profile if profile
      @rspec_reporter = RSpec::Core::Reporter.new(@config)
      load_formatters(formatter_config)
    end

    def report(info)
      print_banner(info)
      @rspec_reporter.report(nil) do
        if @seed_used
          @rspec_reporter.notify(:seed, RSpec::Core::Notifications::SeedNotification.new(@seed, true))
        end
        r = yield self
        if @reported_seeds.size > 1
          @err.puts "turbo_tests: rspec processes used different seeds (#{@reported_seeds.join(", ")}); pass --seed N to give every process the same one"
        end
        if @workers_used_seed
          @config.seed = @reported_seeds.first || @seed
          @config.define_singleton_method(:seed_used?) { true }
        end
        r
      end
    ensure
      close_opened_files
    end

    def handle(row)
      worker = row[:worker]
      case row[:type].to_s
      when "example_passed"
        ex = build_example(row[:example])
        @rspec_reporter.example_started(ex)
        @rspec_reporter.example_passed(ex)
      when "example_pending"
        ex = build_example(row[:example])
        @rspec_reporter.example_started(ex)
        @rspec_reporter.example_pending(ex)
      when "example_failed"
        ex = build_example(row[:example])
        @failed_workers << worker if worker
        @rspec_reporter.example_started(ex)
        @rspec_reporter.example_failed(ex)
        return :failure
      when "group_started"
        @rspec_reporter.example_group_started(FakeExampleGroup.from_obj(row[:group]))
      when "group_finished"
        @rspec_reporter.example_group_finished(FakeExampleGroup.from_obj(row[:group]))
      when "message"
        handle_message(row[:message].to_s, worker)
      when "seed"
        if row[:seed_used]
          @workers_used_seed = true
          @reported_seeds |= [row[:seed]]
        end
      end
      nil
    end
    def worker_crashed(worker_id, files, status)
      record_worker_error(worker_id, "Worker #{worker_id} exited with status #{status} before finishing. Files: #{files.join(" ")}")
    end

    def worker_hung(worker_id, files, timeout)
      record_worker_error(worker_id, "Worker #{worker_id} did not exit #{format("%g", timeout.to_f)}s after finishing RSpec; killed. Files: #{files.join(" ")}")
    end

    def print_failed_groups(worker_files)
      return unless worker_files

      worker_files.select { |id, _| @failed_workers.include?(id) }.sort.each do |id, files|
        @out.puts "Group that failed (worker #{id}): #{files.join(" ")}"
      end
    end

    def success?
      @rspec_reporter.failed_examples.empty? && @errors_outside_of_examples_count.zero? && @worker_errors.zero?
    end

    def examples
      @rspec_reporter.examples
    end

    def failed_examples
      @rspec_reporter.failed_examples
    end

    def flush
      @out.flush if @out.respond_to?(:flush)
    end

    private

    def load_formatters(formatter_config)
      loader = RSpec::Core::Formatters::Loader.new(@rspec_reporter)
      Array(formatter_config).each do |cfg|
        name = cfg[:name]
        outputs = Array(cfg[:outputs])
        outputs = ["-"] if outputs.empty?
        outputs.each do |path|
          stream = path == "-" ? @out : open_output(path)
          loader.add(name, stream)
        end
      end
    rescue ArgumentError, NameError, LoadError => e
      close_opened_files
      raise Error, e.message.lines.first.to_s.strip
    end

    def open_output(path)
      dir = File.dirname(path)
      FileUtils.mkdir_p(dir) unless File.directory?(dir)
      file = File.open(path, "w")
      @opened_files << file
      file
    end

    def close_opened_files
      @opened_files.each do |file|
        begin
          next if file.closed?

          file.flush
          file.close
        rescue IOError, SystemCallError
          nil
        end
      end
      @opened_files.clear
    end

    def build_example(obj)
      ex = FakeExample.from_obj(obj || {})
      file = ex.example_group && ex.example_group.file_path
      if file && !@registered_spec_files.include?(file)
        @registered_spec_files << file
        loaded = RSpec.configuration.respond_to?(:loaded_spec_files) && RSpec.configuration.loaded_spec_files
        loaded << File.expand_path(file) if loaded.respond_to?(:<<)
      end
      ex
    end

    def handle_message(text, worker)
      return if text == NO_EXAMPLES_FOUND || text == ALL_FILTERED_OUT
      if RUN_OPTIONS =~ text || text.start_with?(ALL_FILTERED_OUT)
        return if @announcements.include?(text)

        @announcements << text
      elsif ERROR_OUTSIDE =~ text
        @errors_outside_of_examples_count += 1
        count = @rspec_reporter.instance_variable_get(:@non_example_exception_count).to_i + 1
        @rspec_reporter.instance_variable_set(:@non_example_exception_count, count)
        @failed_workers << worker if worker
      end
      @rspec_reporter.message(text)
    end

    def record_worker_error(worker_id, line)
      @worker_errors += 1
      @failed_workers << worker_id
      @err.puts(line)
      @err.flush if @err.respond_to?(:flush)
      @rspec_reporter.message(line)
    end

    def print_banner(info)
      workers = info[:workers].to_i
      files = info[:files].to_i
      @out.puts "#{RSpec::Core::Formatters::Helpers.pluralize(workers, "worker")} for #{RSpec::Core::Formatters::Helpers.pluralize(files, "spec file")}"
      numbers = Array(info[:test_env_numbers])
      return if workers <= 1 || numbers.empty?

      @out.puts "TEST_ENV_NUMBER: #{numbers.map { |n| n.to_s.empty? ? '""' : n.to_s }.join(", ")}"
    end
  end
end
