require_relative "lifecycle_helper"

# Each `rspec` process of the command pool picks its own seed when random
# order is set in spec_helper, where the parent cannot see it.
RSpec.describe "seeds in the command pool (fixtures/reporter/random_order/spec_helper)" do
  let(:fixture) { File.join(LifecycleHelper::ROOT, "fixtures/reporter/random_order/spec_helper") }

  it "says so when the rspec processes did not share a seed" do
    result = turbo_tests("--pool", "command", "-n", "2", "--no-runtime-log", "spec", chdir: fixture)

    expect(result.exitstatus).to eq(0), result.to_s
    expect(plain(result.stderr)).to match(/rspec processes used different seeds \(\d+, \d+\); pass --seed/)
  end

  it "stays quiet when --seed gives every process the same one" do
    result = turbo_tests("--pool", "command", "-n", "2", "--seed", "1234", "--no-runtime-log", "spec", chdir: fixture)

    expect(result.exitstatus).to eq(0), result.to_s
    expect(plain(result.stderr)).not_to include("different seeds")
  end
end
