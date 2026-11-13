require_relative "lifecycle_helper"

# ruby/ruby builds out of tree: turbo_tests starts in the build directory,
# gets absolute spec paths, and its RSPEC_EXECUTABLE runs rspec in the source
# directory. Example ids are then relative to another directory than the
# parent's.
RSpec.describe "runtime log when rspec runs in another directory (fixtures/lifecycle/runtimes)" do
  it "still records each file's own time for a group of files" do
    fixture = File.join(LifecycleHelper::ROOT, LifecycleHelper::FIXTURES, "runtimes")
    Dir.mktmpdir("elsewhere", LifecycleHelper.tmp_root) do |dir|
      log = File.join(dir, "runtime.log")
      result = turbo_tests("-n", "1", "--runtime-log", log,
        File.join(fixture, "slow_spec.rb"), File.join(fixture, "fast_spec.rb"),
        chdir: dir,
        env: {"RSPEC_EXECUTABLE" => "#{RbConfig.ruby} #{File.join(fixture, "rspec_elsewhere.rb")}",
              "RSPEC_CHDIR" => LifecycleHelper::ROOT})

      expect(result.exitstatus).to eq(0), result.to_s
      expect(plain(result.stdout)).to include("(command)", "2 examples, 0 failures")
      times = TurboTests::RuntimeLog.parse(File.read(log))
      slow = times.find { |path, _| path.end_with?("slow_spec.rb") }
      fast = times.find { |path, _| path.end_with?("fast_spec.rb") }
      expect(slow && fast).to be_truthy, times.inspect
      expect(slow.last).to be > fast.last * 3
    end
  end
end
