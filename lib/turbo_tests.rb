# frozen_string_literal: true

require "rspec/core"

require "turbo_tests/version"
require "turbo_tests/options"
require "turbo_tests/protocol"
require "turbo_tests/files"
require "turbo_tests/runtime_log"
require "turbo_tests/scheduler"
require "turbo_tests/fake_example"
require "turbo_tests/reporter"
require "turbo_tests/json_rows_formatter"
require "turbo_tests/runner"

module TurboTests
  class Error < StandardError; end

  autoload :CLI, "turbo_tests/cli"
end
