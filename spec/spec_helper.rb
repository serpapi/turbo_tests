require "bundler/setup"
require "turbo_tests"

# When this suite itself runs with RSPEC_EXECUTABLE set (CI's command-pool
# job), every nested command-pool run the specs start would use it too.
ENV.delete("RSPEC_EXECUTABLE")

RSpec.configure do |config|
  config.filter_run_excluding(posix: true) if Gem.win_platform?

  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect

    c.max_formatted_output_length = 200
  end
end
