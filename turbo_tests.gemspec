require_relative "lib/turbo_tests/version"

Gem::Specification.new do |spec|
  spec.name = "turbo_tests"
  spec.version = TurboTests::VERSION

  spec.summary = "Run an RSpec suite across parallel worker processes and read it as one rspec run."
  spec.description = "Runs one rspec process per LPT-balanced group of spec files and replays their results " \
                     "incrementally through RSpec's own reporter and formatters. Bounds hung worker shutdown " \
                     "with --exit-timeout. Depends on rspec-core only."
  spec.homepage = "https://github.com/serpapi/turbo_tests"
  spec.license = "MIT"

  spec.authors = ["Illia Zub"]
  spec.email = ["ilya@serpapi.com"]

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = "https://github.com/serpapi/turbo_tests/tree/master"
  spec.metadata["changelog_uri"] = "https://github.com/serpapi/turbo_tests/blob/master/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "https://github.com/serpapi/turbo_tests/issues"

  spec.required_ruby_version = ">= 2.4"

  spec.add_dependency "rspec-core", ">= 3.10"

  spec.files = Dir.chdir(File.expand_path("..", __FILE__)) do
    `git ls-files -z`.split("\x0").reject do |f|
      f.match(%r{^(test|spec|features|fixtures)/|^\.(github|gitignore|rspec)|^(Gemfile|Rakefile)|^bin/(?!turbo_tests$)})
    end
  end

  spec.executables = ["turbo_tests"]
end
