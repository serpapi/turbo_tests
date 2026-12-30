# frozen_string_literal: true

require "optparse"
require "shellwords"

module TurboTests
  class CLI
    PARALLEL_OPTS_FILES = [".rspec_parallel", "spec/parallel_spec.opts", "spec/spec.opts"].freeze

    def initialize(argv)
      @argv = argv.dup
    end

    def run
      options = begin
        parse
      rescue OptionParser::ParseError => e
        $stderr.puts "turbo_tests: #{e.message}"
        $stderr.puts "Run `turbo_tests --help` for usage."
        exit 1
      end

      options.requires.each { |f| require(f) }

      exitstatus = begin
        TurboTests::Runner.run(options)
      rescue TurboTests::Error => e
        $stderr.puts "turbo_tests: #{e.message}"
        1
      end

      exit exitstatus
    end

    def parse
      options = Options.new(start_time: RSpec::Core::Time.now)
      argv, rspec_args, files = split_passthrough(@argv)
      argv.shift if argv.first == "rspec"
      @forwarded = []

      parser(options).parse!(argv)

      options.files = argv + files
      options.rspec_args = parallel_opts_args(rspec_args) + rspec_args
      options.rspec_args.concat(Shellwords.split(options.test_options)) if options.test_options
      options.rspec_args.concat(@forwarded)
      options.workers ||= Options.default_workers
      finalize_formatters(options)
      options
    end

    private

    def split_passthrough(argv)
      own, rest = split_at_separator(argv)
      [own, *split_at_separator(rest)]
    end

    def split_at_separator(argv)
      index = argv.index("--")
      index ? [argv[0...index], argv[(index + 1)..-1]] : [argv, []]
    end

    def positive_integer(value, default)
      number = Integer(value)
      number < 1 ? default : number
    rescue ArgumentError, TypeError
      default
    end

    def parser(options)
      OptionParser.new do |opts|
        opts.banner = <<~BANNER
          Run RSpec in parallel workers, giving each ENV['TEST_ENV_NUMBER'] ('1', '2', '3', ...).

          Usage: turbo_tests [options] [files or directories] [-- rspec options [-- files]]

          Options:
        BANNER

        opts.on("-n", "-w", "--workers N", Integer, "Number of workers (default: PARALLEL_TEST_PROCESSORS or CPUs)") do |n|
          raise OptionParser::InvalidArgument, "workers must be >= 1" if n < 1

          options.workers = n
        end

        opts.on("-r", "--require PATH", "Require a file in the parent process (e.g. a custom formatter)") do |f|
          options.requires << f
        end

        opts.on("-f", "--format FORMATTER", "Formatter: progress (p), documentation (d), json (j), failures (f), or class") do |name|
          options.formatters << {name: name, outputs: []}
        end

        opts.on("-o", "--out FILE", "Write formatter output to a file instead of $stdout") do |filename|
          options.formatters << {name: "progress", outputs: []} if options.formatters.empty?
          options.formatters.last[:outputs] << filename
        end

        opts.on("-t", "--tag TAG", "Run examples with the specified tag") { |tag| options.tags << tag }
        opts.on("--seed SEED", "Seed for rspec (forces random order)") { |seed| options.seed = Integer(seed).to_s }
        opts.on("--order TYPE", "Forwarded to rspec: defined, rand[:SEED], random[:SEED], recently-modified") { |o| options.order = o }
        opts.on("--fail-fast=[N]", "Stop workers after N failures (default 1)") { |n| options.fail_fast = positive_integer(n, 1) }
        opts.on("--pattern PATTERN", "Load files matching pattern") { |p| options.pattern = p }
        opts.on("--exclude-pattern PATTERN", "Skip files matching pattern") { |p| options.exclude_pattern = p }
        opts.on("--default-path PATH", "Directory used when no files are given") { |p| options.default_path = p }
        opts.on("--group-by TYPE", [:runtime, :filesize, :found], "Weights: runtime (default), filesize, found") { |t| options.group_by = t }

        opts.on("--only-group LIST", Array, "Split files into static groups and run only these (1-based, e.g. 2,3)") do |list|
          options.only_group = list.map { |item| Integer(item) }
          raise OptionParser::InvalidArgument, "groups are 1-based" if options.only_group.any? { |g| g < 1 }
        end

        opts.on("--groups N", Integer, "Number of static groups (default: number of workers)") do |n|
          raise OptionParser::InvalidArgument, "groups must be >= 1" if n < 1

          options.groups = n
        end

        opts.on("--runtime-log FILE", "Location of recorded test runtimes") { |f| options.runtime_log = f }
        opts.on("--no-runtime-log", "Do not record runtimes after the run") { options.record_runtime = false }
        opts.on("--record-runtime", "Record runtimes after the run (default)") { options.record_runtime = true }
        opts.on("--first-is-1", "First worker gets TEST_ENV_NUMBER=1 (default)") { options.first_is_1 = true }
        opts.on("--first-is-blank", "First worker gets TEST_ENV_NUMBER=''") { options.first_is_1 = false }
        opts.on("--nice", "Run workers with lower CPU priority") { options.nice = true }

        opts.on("--exit-timeout SECONDS", Float, "Kill workers that do not exit SECONDS after finishing (default 60, 0 = wait forever)") do |s|
          raise OptionParser::InvalidArgument, "exit timeout must be >= 0" if s < 0

          options.exit_timeout = s
        end

        opts.on("--print-failed-group", "Print the files run by each worker that had a failure") { options.print_failed_group = true }
        opts.on("-p", "--profile [N]", "Show the N slowest examples (default 10)") do |n|
          if n.nil? || n =~ /\A\d+\z/
            options.profile = positive_integer(n, 10)
          else
            argv.unshift(n)
            options.profile = 10
          end
        end
        opts.on("--only-failures", "Run only examples that failed last time") { options.only_failures = true }

        opts.on("--next-failure", "rspec --next-failure: --only-failures --fail-fast --order defined") do
          options.next_failure = true
          options.only_failures = true
          options.fail_fast ||= 1
          options.order ||= "defined"
        end

        opts.on("-v", "--verbose", "More output") { options.verbose = true }
        opts.on("--test-options OPTIONS", "Extra rspec options as one string") { |o| options.test_options = o }
        opts.on("--failure-exit-code CODE", Integer, "Exit status when examples fail") { |c| @forwarded.push("--failure-exit-code", c.to_s) }
        opts.on("--version", "Print version") { puts TurboTests::VERSION; exit 0 }
        opts.on_tail("-h", "--help", "Show this help") { puts opts; exit 0 }
      end
    end

    def parallel_opts_args(rspec_args)
      return [] if rspec_args.any? { |arg| arg.start_with?("--options", "-O") }

      file = PARALLEL_OPTS_FILES.detect { |f| File.file?(f) }
      file ? ["--options", file] : []
    end

    def finalize_formatters(options)
      options.formatters.each { |f| f[:outputs] << "-" if f[:outputs].empty? }
    end
  end
end
