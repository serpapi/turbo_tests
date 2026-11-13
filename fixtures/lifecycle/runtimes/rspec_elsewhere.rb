# Stands in for an RSPEC_EXECUTABLE that runs rspec from another directory
# than turbo_tests was started in (ruby/ruby: `ruby -C $(srcdir) ... rspec`).
Dir.chdir(ENV.fetch("RSPEC_CHDIR"))
load Gem.bin_path("rspec-core", "rspec")
