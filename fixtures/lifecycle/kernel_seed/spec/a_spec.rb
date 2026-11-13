RSpec.describe "Kernel#rand under --seed" do
  it "starts from the seed" do
    File.write(ENV.fetch("TURBO_TESTS_FIXTURE_RAND"), rand(1_000_000).to_s)
  end
end
