require "open3"
require "tmpdir"

module PricingFixture
  FILES = %w[README.md pricing.rb test.rb].freeze
  DATE = "2000-01-01T00:00:00Z"
  ENVIRONMENT = {
    "PATH" => "/usr/bin:/bin",
    "GIT_CONFIG_NOSYSTEM" => "1",
    "GIT_CONFIG_GLOBAL" => File::NULL,
    "GIT_AUTHOR_DATE" => DATE,
    "GIT_COMMITTER_DATE" => DATE
  }.freeze

  def self.prepare(parent)
    raise ArgumentError, "block required" unless block_given?

    Dir.mktmpdir("pricing-", File.realpath(parent)) do |repo|
      FILES.each do |name|
        source = File.join(__dir__, "template", name)
        File.binwrite(File.join(repo, name), File.binread(source))
      end

      run(repo, "git", "init", "--template=", "--initial-branch=main", "--object-format=sha1")
      run(repo, "git", "config", "user.name", "Pricing Fixture")
      run(repo, "git", "config", "user.email", "pricing@example.invalid")
      run(repo, "git", "config", "core.hooksPath", File::NULL)
      run(repo, "git", "add", "--", *FILES)
      run(repo, "git", "commit", "-m", "Pricing baseline v1")
      yield repo
    end
  end

  def self.pack(destination)
    prepare(Dir.tmpdir) do |repo|
      # Rebuild the index without machine-specific inode and timestamp fields.
      File.delete(File.join(repo, ".git/index"))
      run(repo, "git", "read-tree", "HEAD")
      archive = run(repo, "tar", "--sort=name", "--mtime=@0", "--owner=0", "--group=0",
        "--numeric-owner", "--mode=u+rwX,go-rwx", "--exclude=.git/logs",
        "--exclude=.git/COMMIT_EDITMSG", "-cf", "-", ".")
      File.open(destination, "wxb") { |file| file.write(archive) }
    end
  end

  def self.run(repo, *command)
    output, error, status = Open3.capture3(ENVIRONMENT, *command, chdir: repo, unsetenv_others: true, binmode: true)
    raise "#{command.first} failed: #{error}" unless status.success?

    output
  end
  private_class_method :run
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: ruby fixture.rb NEW_ARCHIVE.tar" unless ARGV.size == 1
  PricingFixture.pack(ARGV.first)
end
