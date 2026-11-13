require_relative "lifecycle_helper"

# A failure that depends on rand, shuffle or Faker data is replayed from the
# printed seed only when the worker's first job sees what `rspec --seed N` sees.
RSpec.describe "Kernel.srand config.seed in spec_helper (fixtures/lifecycle/kernel_seed)" do
  let(:project) { File.join(LifecycleHelper::ROOT, LifecycleHelper::FIXTURES, "kernel_seed") }
  let(:rand_file) { File.join(File.dirname(fixture_log), "rand.txt") }

  # The fixture's .rspec requires spec_helper, so the fork pool loads it in the preloader.
  def run_with(*args)
    result = turbo_tests(*args, "-n", "1", "--no-runtime-log", chdir: project,
      env: {"TURBO_TESTS_FIXTURE_RAND" => rand_file})
    expect(result.exitstatus).to eq(0), result.to_s
    [File.read(rand_file).to_i, plain(result.stdout)[/Randomized with seed (\d+)/, 1]]
  end

  LifecycleHelper::POOLS.each do |pool|
    it "gives a worker's first job the rand of `rspec --seed N` (--pool #{pool})" do
      value, = run_with("--pool", pool, "--seed", "1234")

      expect(value).to eq(Random.new(1234).rand(1_000_000))
    end
  end

  LifecycleHelper::PERSISTENT_POOLS.each do |pool|
    it "seeds rand from the seed the run prints when none is given (--pool #{pool})" do
      value, printed = run_with("--pool", pool)

      expect(printed).not_to be_nil
      expect(value).to eq(Random.new(printed.to_i).rand(1_000_000))
    end
  end
end
