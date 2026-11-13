RSpec.describe TurboTests::Supervisor do
  subject(:supervisor) { described_class.allocate.tap { |s| s.instance_variable_set(:@runtimes, runtimes) } }

  let(:runtimes) { {"spec/b_spec.rb" => 7.0} }
  let(:job) { Struct.new(:files) }

  describe "#time_of" do
    it "prefers the longest key when several end the path" do
      times = {"x_spec.rb" => 1.0, "a/x_spec.rb" => 2.0}

      expect(supervisor.send(:time_of, times, "z/a/x_spec.rb")).to eq(2.0)
      expect(supervisor.send(:time_of, times, "z/y_spec.rb")).to eq(0.0)
    end
  end

  describe "#record_runtimes" do
    it "keeps the recorded time of a file in which no example ran" do
      supervisor.send(:record_runtimes, job.new(["spec/b_spec.rb"]), 0.08, {})
      supervisor.send(:record_runtimes, job.new(["spec/a_spec.rb", "spec/b_spec.rb"]), 4.0, {"spec/a_spec.rb" => 1.0})

      expect(runtimes).to eq("spec/b_spec.rb" => 7.0, "spec/a_spec.rb" => 4.0)
    end
  end
end
