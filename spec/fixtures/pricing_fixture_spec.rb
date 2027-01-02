require "digest"
require_relative "../../fixtures/pricing/fixture"

RSpec.describe PricingFixture do
  let(:checker) { File.expand_path("../../fixtures/pricing/acceptance.rb", __dir__) }

  around do |example|
    Dir.mktmpdir do |parent|
      @parent = parent
      example.run
    end
  end

  def command(repo, *args)
    output, status = Open3.capture2e({ "PATH" => "/usr/bin:/bin" }, *args, chdir: repo, unsetenv_others: true)
    expect(status).to be_success, output
    output.strip
  end

  def check_baseline(repo)
    expect(Dir.children(repo)).to match_array(%w[.git README.md pricing.rb test.rb])
    expect(command(repo, "git", "rev-parse", "HEAD")).to eq("313bdfa03cee53c08073f55bbf3447f23bcb8f53")
    expect(command(repo, "git", "status", "--porcelain")).to be_empty
    expect(command(repo, "git", "remote")).to be_empty
    expect(command(repo, "git", "config", "--local", "user.email")).to eq("pricing@example.invalid")
    expect(command(repo, "git", "config", "--local", "core.hooksPath")).to eq(File::NULL)
    expect(command(repo, RbConfig.ruby, "--disable-gems", "test.rb")).to eq("Subtotal checks passed")
  end

  it "isolates concurrent copies and cleans up only owned directories, even on failure" do
    sentinel = File.join(@parent, "existing")
    File.write(sentinel, "keep")
    expect do
      described_class.prepare(@parent) do |first|
        check_baseline(first)
        File.write(File.join(first, "pricing.rb"), "changed")
        described_class.prepare(@parent) { |second| check_baseline(second) }
        expect(Dir.children(@parent)).to contain_exactly("existing", File.basename(first))
        raise "interrupted"
      end
    end.to raise_error("interrupted")
    expect(Dir.children(@parent)).to eq([ "existing" ])
    expect(File.read(sentinel)).to eq("keep")
  end

  it "packs a reproducible, self-contained Git repository without overwriting files" do
    archive = File.join(@parent, "pricing.tar")
    copy = File.join(@parent, "copy.tar")
    described_class.pack(archive)
    expect { described_class.pack(archive) }.to raise_error(Errno::EEXIST)
    described_class.pack(copy)
    expect(Digest::SHA256.file(copy)).to eq(Digest::SHA256.file(archive))

    Dir.mktmpdir("extract-", @parent) do |repo|
      command(repo, "tar", "-xf", archive)
      command(repo, "git", "fsck", "--strict")
      check_baseline(repo)
    end
  end

  it "rejects missing and incorrect behaviour independently of writable tests" do
    described_class.prepare(@parent) do |repo|
      output, status = acceptance(repo)
      expect(status.exitstatus).to eq(1)
      expect(output).to include("Missing discounted_total")

      File.write(File.join(repo, "test.rb"), "exit 0")
      File.write(File.join(repo, "pricing.rb"), "def Pricing.discounted_total(cents, percent) = cents\n", mode: "a")
      output, status = acceptance(repo)
      expect(status.exitstatus).to eq(1)
      expect(output).to include("Wrong price")
    end
  end

  it "accepts a correct temporary implementation without relying on test.rb" do
    described_class.prepare(@parent) do |repo|
      File.delete(File.join(repo, "test.rb"))
      File.write(File.join(repo, "pricing.rb"), <<~RUBY, mode: "a")
        def Pricing.discounted_total(cents, percent)
          raise ArgumentError unless cents.is_a?(Integer) && cents >= 0
          raise ArgumentError unless percent.is_a?(Integer) && percent.between?(0, 100)

          cents * (100 - percent) / 100
        end
      RUBY
      output, status = acceptance(repo)
      expect(status).to be_success, output
      expect(output.strip).to eq("Pricing accepted")
    end
  end

  def acceptance(repo)
    Open3.capture2e({}, RbConfig.ruby, "--disable-gems", checker, repo, unsetenv_others: true)
  end
end
