require_relative "spec_helper"

RSpec.describe "worker marker" do
  it "is set when the helper loads and when examples run" do
    expect(MARKER_AT_LOAD.to_s).not_to be_empty
    expect(ENV["RSPEC_FORMATTER_OUTPUT_ID"].to_s).not_to be_empty
  end
end
