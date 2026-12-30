# frozen_string_literal: true

require "json"
require "open3"
require "tmpdir"

RSpec.describe "turbo_tests black-box CLI and integration" do
  let(:bin) { File.expand_path("../bin/turbo_tests", __dir__) }

  def run_cli(*args, chdir:, env: {})
    Open3.capture3(env, "bundle", "exec", RbConfig.ruby, bin, *args, chdir: chdir)
  end

  describe "CLI E2E behavior" do
    it "prints the version and runs without loading parallel_tests" do
      Dir.mktmpdir do |dir|
        stdout, _stderr, status = run_cli("--version", chdir: dir)

        expect(status.exitstatus).to eq(0)
        expect(stdout.strip).to eq(TurboTests::VERSION)
        expect($LOADED_FEATURES.grep(%r{/parallel_tests/})).to eq([])
      end
    end

    it "runs specs in parallel, sets TEST_ENV_NUMBER, and writes formatter output files" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "spec"))
        File.write(File.join(dir, "spec/a_spec.rb"), 'RSpec.describe("a") { it("passes") { expect(ENV["TEST_ENV_NUMBER"]).to match(/\A[12]\z/) } }')
        File.write(File.join(dir, "spec/b_spec.rb"), 'RSpec.describe("b") { it("passes") { expect(ENV["TEST_ENV_NUMBER"]).to match(/\A[12]\z/) } }')
        out_file = File.join(dir, "out/report.txt")

        stdout, _stderr, status = run_cli("--no-runtime-log", "-n", "2", "-f", "p", "-o", out_file, "spec", chdir: dir)

        expect(status.exitstatus).to eq(0)
        expect(stdout).to include("2 workers for 2 spec files", "TEST_ENV_NUMBER: 1, 2")
        expect(File.read(out_file)).to include("2 examples, 0 failures")
      end
    end

    it "balances workers via LPT from --runtime-log, prunes deleted files, and records raw group runtimes" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "spec"))
        FileUtils.mkdir_p(File.join(dir, "tmp"))
        assignments_dir = File.join(dir, "assigned")
        FileUtils.mkdir_p(assignments_dir)

        weights = { "a" => 70.0, "b" => 60.0, "c" => 50.0, "d" => 40.0, "e" => 30.0, "f" => 20.0, "g" => 20.0 }
        weights.each_key do |name|
          File.write(File.join(dir, "spec/#{name}_spec.rb"), <<~RUBY)
            RSpec.describe("#{name}") do
              it("records worker") do
                File.write(#{File.join(assignments_dir, name).inspect}, ENV.fetch("TEST_ENV_NUMBER"))
              end
            end
          RUBY
        end

        runtime_log = File.join(dir, "tmp/turbo_runtime_rspec.log")
        seeded = weights.map { |k, v| "spec/#{k}_spec.rb:#{v}" } + ["spec/deleted_spec.rb:99.0"]
        File.write(runtime_log, "#{seeded.join("\n")}\n")

        spec_args = %w[g f e d c b a].map { |k| "spec/#{k}_spec.rb" }
        _stdout, _stderr, status = run_cli("-n", "3", "--runtime-log", runtime_log, *spec_args, chdir: dir)

        expect(status.exitstatus).to eq(0)

        by_worker = weights.keys.group_by { |k| File.read(File.join(assignments_dir, k)) }.values.map(&:sort)
        expect(by_worker).to contain_exactly(%w[a f g], %w[b e], %w[c d])

        saved = File.read(runtime_log)
        expect(saved).not_to include("deleted_spec.rb")
        recorded = TurboTests::RuntimeLog.parse(saved)
        expect(recorded.keys).to match_array(weights.keys.map { |k| "spec/#{k}_spec.rb" })
        # Raw group runtimes stay sub-second (not inflated by worker Ruby/RSpec boot duration or prior 70s seed)
        expect(recorded.values).to all(be < 0.2)
      end
    end

    it "falls back to file size when no runtime log is used and supports --groups / --only-group / --group-by found" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "spec"))
        assigned = File.join(dir, "assigned")
        FileUtils.mkdir_p(assigned)

        %w[s1 big s2 s3].each do |name|
          padding = name == "big" ? "# #{"x" * 4000}\n" : ""
          File.write(File.join(dir, "spec/#{name}_spec.rb"), <<~RUBY)
            #{padding}RSpec.describe("#{name}") do
              it("tracks worker") do
                File.write(#{File.join(assigned, name).inspect}, ENV.fetch("TEST_ENV_NUMBER"))
              end
            end
          RUBY
        end

        files = %w[s1 big s2 s3].map { |n| "spec/#{n}_spec.rb" }
        _out, _err, status = run_cli("--no-runtime-log", "-n", "2", *files, chdir: dir)
        expect(status.exitstatus).to eq(0)
        buckets = %w[s1 big s2 s3].group_by { |n| File.read(File.join(assigned, n)) }.values.map(&:sort)
        expect(buckets).to contain_exactly(["big"], %w[s1 s2 s3])

        FileUtils.rm_rf(assigned)
        FileUtils.mkdir_p(assigned)
        out2, _err2, status2 = run_cli(
          "--no-runtime-log", "--groups", "2", "--only-group", "2", "--group-by", "found", "-n", "2", *files,
          chdir: dir
        )
        expect(status2.exitstatus).to eq(0)
        expect(out2).to include("2 examples, 0 failures")
        expect((Dir.entries(assigned) - %w[. ..]).sort).to eq(%w[big s3])
      end
    end

    it "preserves mid-line non-UTF8 passthrough stdout without corrupting worker JSON frames" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "spec"))
        File.write(File.join(dir, "spec/binary_out_spec.rb"), <<~'RUBY')
          RSpec.describe("binary stdout") do
            it("prints non-UTF8 bytes without trailing newline before formatter events") do
              $stdout.binmode
              $stdout.write("hello \xFF".b)
              $stdout.flush
              expect(1).to eq(1)
              $stdout.write("plain\n".b)
              $stdout.flush
            end
          end
        RUBY

        stdout, _stderr, status = run_cli("--no-runtime-log", "-n", "1", "spec/binary_out_spec.rb", chdir: dir)

        expect(status.exitstatus).to eq(0)
        expect(stdout.b).to include("hello \xFF".b)
        expect(stdout.b).to include("plain\n".b)
        expect(stdout.b).to include("1 example, 0 failures".b)
      end
    end

    it "records before(:context) and shared-example wall time against the spec file" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "spec/support"))
        File.write(File.join(dir, "spec/support/shared.rb"), <<~RUBY)
          RSpec.shared_examples "slow shared" do
            before(:context) { sleep 0.25 }
            it("passes") { expect(1).to eq(1) }
          end
        RUBY
        File.write(File.join(dir, "spec/shared_only_spec.rb"), <<~RUBY)
          require_relative "support/shared"
          RSpec.describe("shared") { it_behaves_like "slow shared" }
        RUBY
        File.write(File.join(dir, "spec/fast_spec.rb"), 'RSpec.describe("fast") { it("passes") { expect(1).to eq(1) } }')
        runtime_log = File.join(dir, "tmp/runtime.log")

        _stdout, _stderr, status = run_cli(
          "-n", "1", "--runtime-log", runtime_log, "spec/shared_only_spec.rb", "spec/fast_spec.rb",
          chdir: dir
        )

        expect(status.exitstatus).to eq(0)
        times = TurboTests::RuntimeLog.parse(File.read(runtime_log))
        expect(times["spec/shared_only_spec.rb"]).to be > 0.2
        expect(times["spec/shared_only_spec.rb"]).to be > times["spec/fast_spec.rb"] * 5
      end
    end

    it "fails cleanly when RSPEC_EXECUTABLE has unmatched quotes", :posix do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "spec"))
        File.write(File.join(dir, "spec/a_spec.rb"), 'RSpec.describe("a") { it("passes") { expect(1).to eq(1) } }')

        stdout, stderr, status = run_cli(
          "--no-runtime-log", "-n", "1", "spec/a_spec.rb",
          chdir: dir,
          env: { "RSPEC_EXECUTABLE" => "'/unterminated" }
        )

        expect(status.exitstatus).not_to eq(0)
        expect(stdout + stderr).to include("invalid RSPEC_EXECUTABLE")
      end
    end

    it "kills a worker that hangs after finishing RSpec when --exit-timeout expires", :posix do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "spec"))
        File.write(File.join(dir, "spec/hang_spec.rb"), <<~RUBY)
          at_exit { sleep 30 }
          RSpec.describe("hang") { it("passes") { expect(true).to be(true) } }
        RUBY

        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        stdout, stderr, status = run_cli("--no-runtime-log", "-n", "1", "--exit-timeout", "1", "spec/hang_spec.rb", chdir: dir)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0

        expect(status.exitstatus).to eq(1)
        expect(elapsed).to be < 10.0
        expect(stdout + stderr).to include("Worker 1 did not exit 1s after finishing RSpec; killed")
      end
    end

    it "reports a crashed worker and exits non-zero" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "spec"))
        File.write(File.join(dir, "spec/crash_spec.rb"), 'RSpec.describe("crash") { it("dies") { exit!(42) } }')

        stdout, stderr, status = run_cli("--no-runtime-log", "-n", "1", "spec/crash_spec.rb", chdir: dir)

        expect(status.exitstatus).to be > 0
        expect(stdout + stderr).to include("Worker 1 exited with status 42 before finishing")
      end
    end

    it "aggregates failures, pending, and non-example errors across multiple workers natively" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "spec"))
        File.write(File.join(dir, "spec/a_spec.rb"), <<~RUBY)
          RSpec.describe("a") do
            it("passes") { expect(1).to eq(1) }
            it("fails") { expect(1).to eq(2) }
            xit("is pending") {}
          end
        RUBY
        File.write(File.join(dir, "spec/b_spec.rb"), 'raise "load boom"')

        stdout, _stderr, status = run_cli("--no-runtime-log", "-n", "2", "spec", chdir: dir)

        expect(status.exitstatus).to eq(1)
        expect(stdout).to include("load boom")
        expect(stdout).to include("3 examples, 1 failure, 1 pending, 1 error occurred outside of examples")
      end
    end

    describe "formatter outputs" do
      def write_specs(dir)
        FileUtils.mkdir_p(File.join(dir, "spec"))
        File.write(File.join(dir, "spec/a_spec.rb"), 'RSpec.describe("a") { it("passes") { print "user output" } }')
        File.write(File.join(dir, "spec/b_spec.rb"), 'RSpec.describe("b") { it("fails") { expect(1).to eq(2) } }')
      end

      it "keeps the console formatter on stdout and merges workers into one JSON and one JUnit file" do
        Dir.mktmpdir do |dir|
          write_specs(dir)
          File.write(File.join(dir, "junit_formatter.rb"), <<~'RUBY')
            class JunitFormatter
              RSpec::Core::Formatters.register self, :dump_summary
              def initialize(output); @output = output; end
              def dump_summary(summary)
                @output.puts '<?xml version="1.0" encoding="UTF-8"?>'
                @output.puts "<testsuite name=\"rspec\" tests=\"#{summary.example_count}\" failures=\"#{summary.failure_count}\">"
                summary.examples.each { |e| @output.puts "  <testcase name=\"#{e.full_description}\"/>" }
                @output.puts "</testsuite>"
              end
            end
          RUBY

          stdout, _stderr, status = run_cli(
            "--no-runtime-log", "-n", "2", "-f", "documentation", "-f", "json", "-o", "out/rspec.json",
            "-r", "./junit_formatter.rb", "-f", "JunitFormatter", "-o", "out/junit.xml",
            chdir: dir
          )

          expect(status.exitstatus).to eq(1)
          expect(stdout).to include("fails (FAILED - 1)", "user output", "2 examples, 1 failure")
          expect(stdout).not_to include("<testsuite", '"summary_line"')

          json = JSON.parse(File.read(File.join(dir, "out/rspec.json")))
          expect(json["examples"].map { |e| e["full_description"] }).to contain_exactly("a passes", "b fails")
          expect(json["summary"]).to include("example_count" => 2, "failure_count" => 1)
          expect(json["summary_line"]).to eq("2 examples, 1 failure")

          junit = File.read(File.join(dir, "out/junit.xml"))
          expect(junit).to match(/\A<\?xml[^>]*\?>\s*<testsuites>.*<\/testsuites>\s*\z/m)
          expect(junit.scan("<?xml").size).to eq(1)
          expect(junit.scan("<testcase ").size).to eq(2)
        end
      end

      it "uses formatters from .rspec_parallel, with per-worker ERB paths, unless -f is given" do
        Dir.mktmpdir do |dir|
          write_specs(dir)
          File.write(File.join(dir, ".rspec_parallel"), <<~'ERB')
            --format documentation
            --format json
            --out out/rspec<%= ENV["TEST_ENV_NUMBER"] %>.json
          ERB

          stdout, _stderr, status = run_cli("--no-runtime-log", "-n", "2", chdir: dir)

          expect(status.exitstatus).to eq(1)
          expect(stdout).to include("fails (FAILED - 1)", "2 examples, 1 failure")
          reports = %w[1 2].map { |n| JSON.parse(File.read(File.join(dir, "out/rspec#{n}.json"))) }
          expect(reports.map { |r| r["summary"]["example_count"] }).to eq([1, 1])

          stdout, = run_cli("--no-runtime-log", "-n", "2", "-f", "progress", chdir: dir)
          expect(stdout).not_to include("fails (FAILED - 1)")
        end
      end

      it "still reads worker results when SPEC_OPTS sets a formatter and lets explicit -f/-o win" do
        Dir.mktmpdir do |dir|
          write_specs(dir)

          stdout, stderr, = run_cli("--no-runtime-log", "-n", "2", chdir: dir, env: {"SPEC_OPTS" => "--format documentation"})

          expect(stdout).to include("fails (FAILED - 1)", "2 examples, 1 failure")
          expect(stdout + stderr).not_to include("before finishing", "worker error")

          File.write(File.join(dir, "out.json"), "stale")
          run_cli(
            "--no-runtime-log", "-n", "2", "-f", "json", "-o", "out.json",
            chdir: dir, env: {"SPEC_OPTS" => "--format documentation --warnings"}
          )
          expect(JSON.parse(File.read(File.join(dir, "out.json")))["summary"]["example_count"]).to eq(2)

          run_cli("--no-runtime-log", "--pattern", "spec/none_*.rb", "-f", "json", "-o", "out.json", chdir: dir)
          expect(JSON.parse(File.read(File.join(dir, "out.json")))["summary"]["example_count"]).to eq(0)
        end
      end

      it "merges --profile and config.profile_examples into one global top-N across workers (#39)" do
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(File.join(dir, "spec"))
          File.write(File.join(dir, "spec/a_spec.rb"), <<~RUBY)
            RSpec.describe("GroupA") do
              it("slowest a") { sleep 0.12 }
              it("fast a") { expect(1).to eq(1) }
            end
          RUBY
          File.write(File.join(dir, "spec/b_spec.rb"), <<~RUBY)
            RSpec.describe("GroupB") do
              it("second slowest b") { sleep 0.06 }
              it("fast b") { expect(2).to eq(2) }
            end
          RUBY

          # Space-separated `--profile 3` with 2 examples per worker keeps all 3 examples + both groups in stdout & JSON
          stdout, _stderr, status = run_cli(
            "--no-runtime-log", "-n", "2", "--profile", "3", "-f", "progress", "-f", "json", "-o", "out/rspec.json",
            "spec", chdir: dir
          )

          expect(status.exitstatus).to eq(0)
          expect(stdout.scan(/Top \d+ slowest examples/).size).to eq(1)
          expect(stdout.scan(/Top \d+ slowest example groups/).size).to eq(1)
          expect(stdout).to match(/Top 3 slowest examples.*GroupA slowest a.*GroupB second slowest b/m)

          json = JSON.parse(File.read(File.join(dir, "out/rspec.json")))
          expect(json["profile"]["examples"].size).to eq(3)
          expect(json["profile"]["examples"].first(2).map { |e| e["full_description"] })
            .to eq(["GroupA slowest a", "GroupB second slowest b"])
          expect(json["profile"]["groups"].map { |g| g["description"] }).to contain_exactly("GroupA", "GroupB")

          # Also works when enabled via RSpec.configure { |c| c.profile_examples = 1 } without CLI --profile
          File.write(File.join(dir, "spec/profile_helper.rb"), "RSpec.configure { |c| c.profile_examples = 1 }\n")
          stdout2, _stderr2, status2 = run_cli(
            "--no-runtime-log", "-n", "2", "-r", "./spec/profile_helper.rb", chdir: dir
          )
          expect(status2.exitstatus).to eq(0)
          expect(stdout2.scan(/Top \d+ slowest examples/).size).to eq(1)
          expect(stdout2).to include("Top 1 slowest examples", "GroupA slowest a")
          expect(stdout2).not_to include("GroupB second slowest b")
        end
      end

      it "drives a single live Fuubar bar in the parent with renumbered failures, pending, and seed (#23)" do
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(File.join(dir, "spec"))
          File.write(File.join(dir, "fuubar_shim.rb"), <<~'RUBY')
            require "rspec/core/formatters/base_text_formatter"
            class Fuubar < RSpec::Core::Formatters::BaseTextFormatter
              RSpec::Core::Formatters.register self, :start, :example_passed, :example_pending, :example_failed, :message, :close
              FakeBar = Struct.new(:progress, :total, :output) do
                def stopped?; @stopped || progress == total; end
                def stop; @stopped = true; output.puts "BAR #{progress}/#{total}"; end
                def increment
                  self.progress += 1
                  output.print "\r#{progress}/#{total}" if output.respond_to?(:tty?) && output.tty?
                  output.puts "\nBAR #{progress}/#{total}" if progress == total
                end
              end
              attr_accessor :progress, :passed_count, :pending_count, :failed_count
              def initialize(output)
                super
                @passed_count = @pending_count = @failed_count = 0
              end
              def start(notification)
                @progress = FakeBar.new(0, notification.count, output)
                output.puts "START #{notification.count}"
              end
              def example_passed(_n); @passed_count += 1; @progress.increment; end
              def example_pending(_n); @pending_count += 1; @progress.increment; end
              def example_failed(n)
                @failed_count += 1
                output.puts n.fully_formatted(@failed_count)
                @progress.increment
              end
              def message(n); output.puts "MSG #{n.message}"; end
              def close(_n); output.puts "CLOSED #{@passed_count}/#{@pending_count}/#{@failed_count}"; end
            end
          RUBY
          File.write(File.join(dir, "spec/a_spec.rb"), <<~RUBY)
            RSpec.describe("A") do
              it("passes") { expect(1).to eq(1) }
              it("fails a") { expect("a").to eq("b") }
              xit("pend a") {}
            end
          RUBY
          File.write(File.join(dir, "spec/b_spec.rb"), <<~RUBY)
            RSpec.describe("B") do
              it("passes") { RSpec.configuration.reporter.message("live note"); expect(2).to eq(2) }
              it("fails b") { expect("c").to eq("d") }
              xit("pend b") {}
            end
          RUBY

          stdout, _stderr, status = run_cli(
            "--no-runtime-log", "-n", "2", "--seed", "4242",
            "-r", "./fuubar_shim.rb", "-f", "Fuubar", "-f", "json", "-o", "out/rspec.json",
            "--", "--color",
            chdir: dir
          )

          expect(status.exitstatus).to eq(1)
          expect(stdout.scan(/^START \d+/).size).to eq(1)
          expect(stdout).to include("START 6", "MSG live note", "BAR 6/6", "CLOSED 2/2/2")
          stripped = stdout.gsub(/\e\[[0-9;]*m/, "")
          expect(stripped).to include("  1) A fails a", "  2) B fails b").or include("  1) B fails b", "  2) A fails a")
          expect(stripped.scan(/Pending:/).size).to eq(1)
          expect(stripped).to include("  1) A pend a", "  2) B pend b").or include("  1) B pend b", "  2) A pend a")
          expect(stripped.scan(/Failed examples:/).size).to eq(1)
          expect(stripped).to include("rspec ./spec/a_spec.rb:", "rspec ./spec/b_spec.rb:")
          expect(stripped).to include("6 examples, 2 failures, 2 pending")
          expect(stripped.scan(/Randomized with seed 4242/).size).to eq(1)
          expect(JSON.parse(File.read(File.join(dir, "out/rspec.json")))["summary"]["example_count"]).to eq(6)

          # Also activates when --format Fuubar + per-worker ERB --out come from .rspec_parallel
          File.write(File.join(dir, ".rspec_parallel"), <<~'ERB')
            --require ./fuubar_shim.rb
            --format Fuubar
            --format json
            --out out/w<%= ENV["TEST_ENV_NUMBER"] %>.json
          ERB
          stdout2, = run_cli("--no-runtime-log", "-n", "2", chdir: dir)
          expect(stdout2.scan(/^START \d+/).size).to eq(1)
          expect(stdout2).to include("START 6", "BAR 6/6")
          expect(%w[1 2].map { |n| JSON.parse(File.read(File.join(dir, "out/w#{n}.json")))["summary"]["example_count"] })
            .to eq([3, 3])
        end
      end

      it "streams live Fuubar progress updates over a real PTY before workers finish (#23)", :posix do
        require "pty"
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(File.join(dir, "spec"))
          File.write(File.join(dir, "fuubar_pty.rb"), <<~'RUBY')
            require "rspec/core/formatters/base_text_formatter"
            class Fuubar < RSpec::Core::Formatters::BaseTextFormatter
              RSpec::Core::Formatters.register self, :start, :example_passed, :close
              def start(n); @n = 0; @tot = n.count; output.print "LIVE 0/#{@tot}\r"; output.flush; end
              def example_passed(_); @n += 1; output.print "LIVE #{@n}/#{@tot}\r"; output.flush; end
              def close(_); output.puts "\nDONE #{@n}/#{@tot}"; output.flush; end
            end
          RUBY
          File.write(File.join(dir, "spec/a_spec.rb"), 'RSpec.describe("A") { it("fast") { expect(1).to eq(1) }; it("slow") { sleep 0.25 } }')
          File.write(File.join(dir, "spec/b_spec.rb"), 'RSpec.describe("B") { it("mid") { sleep 0.1 } }')

          chunks = []
          gemfile = ENV["BUNDLE_GEMFILE"] || File.expand_path("../Gemfile", __dir__)
          PTY.spawn({"BUNDLE_GEMFILE" => gemfile}, "bundle", "exec", RbConfig.ruby, bin,
                    "--no-runtime-log", "-n", "2", "-r", "./fuubar_pty.rb", "-f", "Fuubar", chdir: dir) do |r, _w, pid|
            begin
              while (c = r.readpartial(1024)); chunks << [Process.clock_gettime(Process::CLOCK_MONOTONIC), c]; end
            rescue EOFError, Errno::EIO
              nil
            end
            Process.wait2(pid)
          end
          joined = chunks.map(&:last).join
          expect(joined).to include("LIVE 0/3", "LIVE 1/3", "DONE 3/3", "3 examples, 0 failures")
          t_tick = chunks.detect { |_, c| c.include?("LIVE 1/3") }[0]
          t_done = chunks.detect { |_, c| c.include?("DONE 3/3") }[0]
          expect(t_tick).to be < (t_done - 0.08)
        end
      end
    end
  end

  # Unit guards only for OS-specific / race-only paths unreachable from a deterministic POSIX CLI run.
  describe "OS and PID-reuse guards" do
    it "preserves Windows backslash paths in RSPEC_EXECUTABLE" do
      allow(TurboTests::Runner).to receive(:windows?).and_return(true)

      expect(TurboTests::Runner.rspec_command("RSPEC_EXECUTABLE" => 'C:\Ruby\bin\rspec --color'))
        .to eq(['C:\Ruby\bin\rspec', "--color"])
    end

    it "never signals already-reaped worker slots" do
      runner = TurboTests::Runner.new(TurboTests::Options.new)
      reaped = TurboTests::Runner::Slot.new(1, nil, 99_999, 99_999)
      reaped.exit_info = :exited

      expect(Process).not_to receive(:kill)
      runner.send(:signal_slot, reaped, "TERM")
    end
  end
end
