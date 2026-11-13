RSpec.configure do |config|
  config.example_status_persistence_file_path = ENV.fetch("STATUS_FILE")
end
