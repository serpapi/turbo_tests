require_relative "lifecycle_helper"

# 2.x set RSPEC_FORMATTER_OUTPUT_ID in every worker, and suites test for it:
# RubyGems skips its one-time setup when it is present.
RSpec.describe "RSPEC_FORMATTER_OUTPUT_ID in workers (fixtures/lifecycle/worker_marker)" do
  LifecycleHelper::POOLS.each do |pool|
    context "with --pool #{pool}" do
      it "is set, as it was in 2.x" do
        result = turbo_tests("--pool", pool, "-n", "1", "--no-runtime-log", "#{LifecycleHelper::FIXTURES}/worker_marker",
          env: {"RSPEC_FORMATTER_OUTPUT_ID" => nil})

        expect(result.exitstatus).to eq(0), result.to_s
        expect(plain(result.stdout)).to include("1 example, 0 failures")
      end
    end
  end
end
