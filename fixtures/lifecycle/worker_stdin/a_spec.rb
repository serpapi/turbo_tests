RSpec.describe "a worker's stdin" do
  it "is at end of file, as under 2.x" do
    expect($stdin.read).to eq("")
  end

  it "is not the job pipe in a child process either" do
    expect(IO.popen([RbConfig.ruby, "-e", "print $stdin.read.size"], in: :in, &:read)).to eq("0")
  end
end
