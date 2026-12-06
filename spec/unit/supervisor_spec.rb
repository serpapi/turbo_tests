RSpec.describe TurboTests::Supervisor do
  subject(:supervisor) do
    described_class.allocate.tap do |s|
      s.instance_variable_set(:@runtimes, runtimes)
      s.instance_variable_set(:@options, options)
    end
  end

  let(:options) { TurboTests::Options.new }

  let(:runtimes) { {"spec/b_spec.rb" => 7.0} }
  let(:job) { Struct.new(:files) }

  describe "#time_of" do
    it "prefers the longest key when several end the path" do
      times = {"x_spec.rb" => 1.0, "a/x_spec.rb" => 2.0}

      expect(supervisor.send(:time_of, times, "z/a/x_spec.rb")).to eq(2.0)
      expect(supervisor.send(:time_of, times, "z/y_spec.rb")).to eq(0.0)
    end
  end

  describe "#record_runtimes" do
    it "keeps the recorded time of a file in which no example ran when the run was filtered" do
      options.tags = ["focus"]
      supervisor.send(:record_runtimes, job.new(["spec/b_spec.rb"]), 0.08, {})
      supervisor.send(:record_runtimes, job.new(["spec/a_spec.rb", "spec/b_spec.rb"]), 4.0, {"spec/a_spec.rb" => 1.0})

      expect(runtimes).to eq("spec/b_spec.rb" => 7.0, "spec/a_spec.rb" => 4.0)
    end

    it "treats rspec filters passed after -- as a filtered run" do
      options.rspec_args = ["--example", "one"]
      supervisor.send(:record_runtimes, job.new(["spec/b_spec.rb"]), 0.08, {})

      expect(runtimes).to eq("spec/b_spec.rb" => 7.0)
    end

    it "records a file that has no example of its own when nothing was filtered, so it is not weighed as unknown forever" do
      supervisor.send(:record_runtimes, job.new(["spec/shared_only_spec.rb"]), 0.08, {})

      expect(runtimes).to include("spec/shared_only_spec.rb" => 0.08)
    end
  end

  describe "deferred exit classification" do
    let(:fake_command_pool_class) do
      Class.new(TurboTests::Pool::Base) do
        def start; nil; end
        def launch_job(handle, _job, _args)
          @on_launch.call(handle)
          handle.launched = true
        end
        def on_launch(&block); @on_launch = block; end
        def enqueue_exit(handle, info); (@pending_exits ||= []) << [handle, info]; end
        def reap; (@pending_exits ||= []).shift(10); end
      end
    end

    it "drains >64KB of buffered rows including close after reap without reporting a false crash" do
      prefix = "MARKER-"
      out_r, out_w = IO.pipe
      out_r.binmode
      out_w.binmode

      pool = fake_command_pool_class.new(options, workers: 1, env_base: {})
      pool.first_env_number = "1"
      pool.on_launch do |handle|
        handle.out_io = out_r
        handle.prefix = prefix
        handle.pid = 12_345
        pool.enqueue_exit(handle, TurboTests::Pool::ExitInfo.new(0, nil))
      end

      # Write >128KB (more than two 64KB chunks) + close in a writer thread so the pipe fills
      writer = Thread.new do
        payload = "#{prefix}#{JSON.generate(type: "example_passed", example: {id: "spec/a_spec.rb[1:1]", run_time: 0.01})}\n"
        1500.times { out_w.write(payload) }
        out_w.write("#{prefix}#{JSON.generate(type: "close")}\n")
        out_w.close
      end

      scheduler = TurboTests::Scheduler.new(["spec/a_spec.rb"], {}, workers: 1, mode: :static)
      reporter = TurboTests::Reporter.from_config([{name: "progress", outputs: ["-"]}], Time.now, 1, false, out: StringIO.new, err: StringIO.new)
      sup = described_class.new(pool, scheduler, reporter, options, out: StringIO.new, err: StringIO.new)

      status = reporter.report(workers: 1, pool: "command", files: 1, test_env_numbers: ["1"], tags: []) { sup.run }
      writer.join

      expect(status).to eq(0)
      expect(reporter.worker_errors).to eq(0)
      expect(reporter.examples.size).to eq(1500)
    end

    it "does not hang when a descendant keeps writing continuously to a reaped worker's pipe" do
      stub_const("TurboTests::Supervisor::DRAIN_GRACE", 0.1)
      out_r, out_w = IO.pipe
      out_r.binmode
      out_w.binmode
      stop_writing = false

      writer = Thread.new do
        chunk = ("x" * 4096 + "\n").b
        until stop_writing
          begin
            out_w.write_nonblock(chunk)
          rescue IO::WaitWritable
            sleep 0.005
          rescue IOError, Errno::EPIPE
            break
          end
        end
        out_w.close unless out_w.closed?
      end

      pool = fake_command_pool_class.new(options, workers: 1, env_base: {})
      pool.first_env_number = "1"
      pool.on_launch do |handle|
        handle.out_io = out_r
        handle.prefix = "MARKER-"
        handle.pid = 12_346
        pool.enqueue_exit(handle, TurboTests::Pool::ExitInfo.new(1, nil))
      end

      scheduler = TurboTests::Scheduler.new(["spec/a_spec.rb"], {}, workers: 1, mode: :static)
      reporter = TurboTests::Reporter.from_config([{name: "progress", outputs: ["-"]}], Time.now, 1, false, out: StringIO.new, err: StringIO.new)
      sup = described_class.new(pool, scheduler, reporter, options, out: StringIO.new, err: StringIO.new)

      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      status = reporter.report(workers: 1, pool: "command", files: 1, test_env_numbers: ["1"], tags: []) { sup.run }
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
      stop_writing = true
      writer.join(1)

      expect(status).to eq(1)
      expect(reporter.worker_errors).to eq(1)
      expect(elapsed).to be < 1.0
    end
  end
end
