RSpec.describe TurboTests::Pool do
  it "refuses a pool name it does not know instead of running another pool" do
    options = TurboTests::Options.new
    options.pool = :auto

    expect { described_class.resolve(options) }.to raise_error(TurboTests::Error, /unknown pool auto/)
  end
end
