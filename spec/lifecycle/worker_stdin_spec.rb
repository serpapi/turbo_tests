require_relative "lifecycle_helper"

# The helper leaves the runner's stdin open, as a terminal or a CI pipe does.
RSpec.describe "stdin of workers (fixtures/lifecycle/worker_stdin)" do
  LifecycleHelper::POOLS.each do |pool|
    it "is empty for examples and their child processes, and later jobs still arrive (--pool #{pool})" do
      result = turbo_tests("--pool", pool, "-n", "1", "--no-runtime-log", "#{LifecycleHelper::FIXTURES}/worker_stdin",
        timeout: 30)

      expect(result.exitstatus).to eq(0), result.to_s
      expect(plain(result.stdout)).to include("3 examples, 0 failures")
    end
  end
end
