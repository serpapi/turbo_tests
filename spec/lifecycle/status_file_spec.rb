require_relative "lifecycle_helper"

# A spec_helper that the spec files require themselves (no `--require` in
# .rspec) is loaded with the first job, after the worker reported its
# configuration. OpenProject re-runs failures from this file.
RSpec.describe "example status file set in a late-loaded spec_helper (fixtures/lifecycle/status_file)" do
  LifecycleHelper::POOLS.each do |pool|
    it "is written with --pool #{pool}" do
      Dir.mktmpdir("status", LifecycleHelper.tmp_root) do |dir|
        file = File.join(dir, "examples.txt")
        result = turbo_tests("--pool", pool, "-n", "1", "--no-runtime-log", "#{LifecycleHelper::FIXTURES}/status_file",
          env: {"STATUS_FILE" => file})

        expect(result.exitstatus).to eq(0), result.to_s
        expect(File.exist?(file) && File.read(file)).to include("a_spec.rb[1:1]", "passed")
      end
    end
  end

  it "prints errors when Ruby warnings are off (RUBYOPT=-W0), as CI images set it" do
    result = turbo_tests("--no-such-option", env: {"RUBYOPT" => "#{ENV["RUBYOPT"]} -W0".strip})

    expect(result.exitstatus).to eq(1)
    expect(plain(result.stderr)).to include("invalid option: --no-such-option")
  end
end
