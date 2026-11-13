require_relative "lifecycle_helper"

# libpq's GSSAPI credential lookup crashes in a forked process on macOS: the
# first connection a forked worker opens segfaults (seen on a Sequel app with
# 10 workers).
RSpec.describe "PGGSSENCMODE in forked workers (fixtures/lifecycle/fork_env)",
  if: RbConfig::CONFIG["host_os"] =~ /darwin/ && TurboTests::Pool.fork_supported? do
  def run_with(env)
    turbo_tests("--pool", "fork", "-n", "1", "--no-runtime-log", "#{LifecycleHelper::FIXTURES}/fork_env", env: env)
  end

  it "is disable on macOS when the user did not set it" do
    result = run_with("PGGSSENCMODE" => nil, "EXPECTED_PGGSSENCMODE" => "disable")

    expect(result.exitstatus).to eq(0), result.to_s
  end

  it "keeps the user's value" do
    result = run_with("PGGSSENCMODE" => "prefer", "EXPECTED_PGGSSENCMODE" => "prefer")

    expect(result.exitstatus).to eq(0), result.to_s
  end
end
