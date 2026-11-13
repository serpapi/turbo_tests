RSpec.describe "fork environment" do
  it "has the expected PGGSSENCMODE" do
    expect(ENV["PGGSSENCMODE"]).to eq(ENV.fetch("EXPECTED_PGGSSENCMODE"))
  end
end
