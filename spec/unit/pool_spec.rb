RSpec.describe TurboTests::Pool do
  it "refuses a pool name it does not know instead of running another pool" do
    options = TurboTests::Options.new
    options.pool = :auto

    expect { described_class.resolve(options) }.to raise_error(TurboTests::Error, /unknown pool auto/)
  end

  it "splits quoted RSPEC_EXECUTABLE paths with spaces safely on POSIX" do
    allow(TurboTests::Pool).to receive(:windows?).and_return(false)

    cmd = TurboTests::Pool::Command.rspec_command("RSPEC_EXECUTABLE" => "'/path with spaces/rspec' --color")

    expect(cmd).to eq(["/path with spaces/rspec", "--color"])
  end

  it "raises TurboTests::Error on unmatched quotes in RSPEC_EXECUTABLE on POSIX" do
    allow(TurboTests::Pool).to receive(:windows?).and_return(false)

    expect {
      TurboTests::Pool::Command.rspec_command("RSPEC_EXECUTABLE" => "'/unterminated")
    }.to raise_error(TurboTests::Error, /invalid RSPEC_EXECUTABLE/)
  end

  it "preserves Windows backslash paths in RSPEC_EXECUTABLE" do
    allow(TurboTests::Pool).to receive(:windows?).and_return(true)

    cmd = TurboTests::Pool::Command.rspec_command("RSPEC_EXECUTABLE" => 'C:\Ruby\bin\rspec --color')

    expect(cmd).to eq(['C:\Ruby\bin\rspec', "--color"])
  end

  it "closes every opened pipe end if Pool::Fork#start fails midway through pipe creation" do
    (1..5).each do |fail_on|
      opened = []
      pool = TurboTests::Pool::Fork.new(TurboTests::Options.new, workers: 2, env_base: {})
      calls = 0
      allow(pool).to receive(:pipe) do
        calls += 1
        raise Errno::EMFILE if calls == fail_on

        pair = IO.pipe
        opened.concat(pair)
        pair
      end

      expect { pool.start }.to raise_error(Errno::EMFILE)
      expect(opened).not_to be_empty if fail_on > 1
      expect(opened.all?(&:closed?)).to be(true)
    end
  end
end
