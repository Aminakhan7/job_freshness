# frozen_string_literal: true

require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

# Intentionally no `bundler/gem_tasks`: its `release` task pushes to Git and RubyGems.
desc "Build the gem into pkg/"
task :build do
  require "fileutils"
  FileUtils.mkdir_p("pkg")
  sh "gem build job_freshness.gemspec --output pkg/job_freshness-#{File.read('lib/job_freshness/version.rb')[/"(.+)"/, 1]}.gem"
end

desc "Run overhead benchmarks"
task :benchmark do
  ruby "benchmark/overhead.rb"
end

desc "Run the demo Rails app scenarios A-H (demo/ has its own Gemfile)"
task :demo do
  require "bundler"
  Bundler.with_unbundled_env do
    Dir.chdir(File.join(__dir__, "demo")) do
      sh "bundle exec ruby bin/scenario all"
    end
  end
end

task default: :spec
