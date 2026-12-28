# frozen_string_literal: true

require "open3"
require "stringio"
require "tmpdir"

RSpec.describe "TurboTests v3 core" do
  describe TurboTests::Scheduler do
    def entries(*paths)
      paths.map { |p| [p] }
    end

    it "assigns heaviest files first via LPT and balances ties" do
      runtimes = {"a" => 7.0, "b" => 6.0, "c" => 5.0, "d" => 4.0, "e" => 3.0, "f" => 2.0, "g" => 2.0}
      scheduler = described_class.new(entries("g", "f", "e", "d", "c", "b", "a"), runtimes, workers: 3)

      expect(scheduler.static_groups).to eq([["a", "g", "f"], ["b", "e"], ["c", "d"]])
      expect(scheduler.jobs.size).to eq(3)
    end

    it "falls back to file size when no runtime is recorded" do
      sizes = {"s1" => 10, "big" => 1000, "s2" => 10, "s3" => 10}
      allow(File).to receive(:size) { |p| sizes.fetch(p) }
      scheduler = described_class.new(entries("s1", "big", "s2", "s3"), {}, workers: 2)

      expect(scheduler.static_groups).to eq([["big"], ["s1", "s2", "s3"]])
    end

    it "supports --only-group and --group-by found" do
      files = entries("a", "b", "c", "d")
      scheduler = described_class.new(files, {}, workers: 2, groups: 2, only_group: [2], group_by: :found)

      expect(scheduler.entries_count).to eq(2)
      expect(scheduler.jobs.flat_map(&:files)).to eq(["b", "d"])
    end
  end

  describe TurboTests::RuntimeLog do
    it "parses, merges, drops deleted files, and saves atomically" do
      Dir.mktmpdir do |dir|
        Dir.chdir(dir) do
          FileUtils.mkdir_p("spec")
          %w[a b].each { |n| File.write("spec/#{n}_spec.rb", "") }
          FileUtils.mkdir_p("tmp")
          File.write("tmp/log", "spec/b_spec.rb:3.5\nspec/gone_spec.rb:1.0\n")

          expect(described_class.save("tmp/log", "spec/a_spec.rb" => 1.25)).to be(true)
          expect(File.read("tmp/log")).to eq("spec/a_spec.rb:1.25\nspec/b_spec.rb:3.5\n")
        end
      end
    end
  end

  describe TurboTests::Protocol do
    it "splits mixed passthrough stdout and prefixed JSON rows including non-UTF8 bytes" do
      reader = TurboTests::Protocol::Reader.new("PFX:")
      buf = TurboTests::Protocol::LineBuffer.new
      lines = []
      buf << "hello \xFFPFX:{\"type\":\"close\"}\nplain\n".b
      buf.each_line { |l| lines << reader.parse_line(l) }

      expect(lines[0]).to eq([[:output, "hello \xFF".b], [:row, {type: "close"}]])
      expect(lines[1]).to eq([[:output, "plain\n".b]])
    end
  end

  describe TurboTests::Runner do
    describe ".rspec_command" do
      it "splits quoted POSIX paths with spaces and rejects unmatched quotes" do
        allow(described_class).to receive(:windows?).and_return(false)

        expect(described_class.rspec_command("RSPEC_EXECUTABLE" => "'/path with spaces/rspec' --color"))
          .to eq(["/path with spaces/rspec", "--color"])
        expect { described_class.rspec_command("RSPEC_EXECUTABLE" => "'/unterminated") }
          .to raise_error(TurboTests::Error, /invalid RSPEC_EXECUTABLE/)
      end

      it "preserves Windows backslash paths" do
        allow(described_class).to receive(:windows?).and_return(true)

        expect(described_class.rspec_command("RSPEC_EXECUTABLE" => 'C:\Ruby\bin\rspec --color'))
          .to eq(['C:\Ruby\bin\rspec', "--color"])
      end
      it "never signals already-reaped worker slots" do
        runner = described_class.new(TurboTests::Options.new)
        reaped = described_class::Slot.new(1, nil, 99_999, 99_999)
        reaped.exit_info = :exited

        expect(Process).not_to receive(:kill)
        runner.send(:signal_slot, reaped, "TERM")
      end

      it "records raw measured group runtimes without inflating by worker boot duration" do
        runner = described_class.new(TurboTests::Options.new)
        job = TurboTests::Scheduler::Job.new(1, ["spec/a_spec.rb", "spec/b_spec.rb"], 2.0, 1)

        runner.send(:record_runtimes, job, 25.0, { "spec/a_spec.rb" => 1.5, "spec/b_spec.rb" => 0.5 })

        expect(runner.instance_variable_get(:@runtimes)).to eq(
          "spec/a_spec.rb" => 1.5,
          "spec/b_spec.rb" => 0.5
        )
      end
    end

    describe "end-to-end execution" do
      let(:bin) { File.expand_path("../bin/turbo_tests", __dir__) }

      def run_cli(*args, chdir:)
        Open3.capture3("bundle", "exec", RbConfig.ruby, bin, "--no-runtime-log", *args, chdir: chdir)
      end

      it "runs specs in parallel, sets TEST_ENV_NUMBER, and writes formatter output files" do
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(File.join(dir, "spec"))
          File.write(File.join(dir, "spec/a_spec.rb"), 'RSpec.describe("a") { it("passes") { expect(ENV["TEST_ENV_NUMBER"]).to match(/\A[12]\z/) } }')
          File.write(File.join(dir, "spec/b_spec.rb"), 'RSpec.describe("b") { it("passes") { expect(ENV["TEST_ENV_NUMBER"]).to match(/\A[12]\z/) } }')
          out_file = File.join(dir, "out/report.txt")

          stdout, _stderr, status = run_cli("-n", "2", "-f", "p", "-o", out_file, "spec", chdir: dir)

          expect(status.exitstatus).to eq(0)
          expect(stdout).to include("2 workers for 2 spec files", "TEST_ENV_NUMBER: 1, 2")
          expect(File.read(out_file)).to include("2 examples, 0 failures")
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
          stdout, stderr, status = run_cli("-n", "1", "--exit-timeout", "1", "spec/hang_spec.rb", chdir: dir)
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

          stdout, stderr, status = run_cli("-n", "1", "spec/crash_spec.rb", chdir: dir)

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

          stdout, _stderr, status = run_cli("-n", "2", "spec", chdir: dir)

          expect(status.exitstatus).to eq(1)
          expect(stdout).to include("load boom")
          expect(stdout).to include("3 examples, 1 failure, 1 pending, 1 error occurred outside of examples")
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

          _stdout, _stderr, status = Open3.capture3(
            "bundle", "exec", RbConfig.ruby, bin,
            "-n", "1", "--runtime-log", runtime_log, "spec/shared_only_spec.rb", "spec/fast_spec.rb",
            chdir: dir
          )

          expect(status.exitstatus).to eq(0)
          times = TurboTests::RuntimeLog.parse(File.read(runtime_log))
          expect(times["spec/shared_only_spec.rb"]).to be > 0.2
          expect(times["spec/shared_only_spec.rb"]).to be > times["spec/fast_spec.rb"] * 5
        end
      end
    end
  end
end
