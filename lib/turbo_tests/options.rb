# frozen_string_literal: true

require "etc"

module TurboTests
  # Run configuration built by the CLI or from the 2.x keyword hash API.
  class Options
    DEFAULT_EXIT_TIMEOUT = 60.0

    attr_accessor :workers, :files, :rspec_args, :formatters, :requires, :tags, :seed, :order,
      :fail_fast, :pattern, :exclude_pattern, :default_path, :group_by, :only_group, :groups,
      :runtime_log, :record_runtime, :first_is_1, :nice, :exit_timeout, :print_failed_group,
      :profile, :only_failures, :next_failure, :verbose, :test_options, :start_time

    def initialize(attributes = {})
      @workers = nil
      @files = []
      @rspec_args = []
      @formatters = []
      @requires = []
      @tags = []
      @seed = nil
      @order = nil
      @fail_fast = nil
      @pattern = nil
      @exclude_pattern = nil
      @default_path = nil
      @group_by = :runtime
      @only_group = []
      @groups = nil
      @runtime_log = nil
      @record_runtime = nil
      @first_is_1 = nil
      @nice = false
      @exit_timeout = DEFAULT_EXIT_TIMEOUT
      @print_failed_group = false
      @profile = nil
      @only_failures = false
      @next_failure = false
      @verbose = false
      @test_options = nil
      @start_time = nil

      attributes.each { |name, value| public_send("#{name}=", value) }
    end

    def self.from_hash(hash)
      options = new
      hash.each do |key, value|
        case key.to_sym
        when :count, :workers, :n then options.workers = value
        when :files then options.files = Array(value)
        when :formatters then options.formatters = value || []
        when :tags then options.tags = value || []
        when :seed then options.seed = value.nil? ? nil : value.to_s
        else
          setter = "#{key}="
          if options.respond_to?(setter)
            options.public_send(setter, value)
          else
            $stderr.puts "turbo_tests: ignoring unknown option #{key.inspect}"
          end
        end
      end
      options
    end

    def self.default_workers
      from_env = ENV["PARALLEL_TEST_PROCESSORS"].to_s
      return from_env.to_i if from_env =~ /\A\s*\d+\s*\z/ && from_env.to_i > 0

      Etc.nprocessors
    end

    def first_env_number(env = ENV)
      return "1" if first_is_1 == true || env["PARALLEL_TEST_FIRST_IS_1"] == "true"
      return "" if first_is_1 == false

      "1"
    end

    def seed_forced?
      !seed.nil? || random_order?
    end

    def random_order?
      !order.nil? && order.to_s.include?("rand")
    end
  end
end
