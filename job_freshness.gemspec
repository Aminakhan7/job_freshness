# frozen_string_literal: true

require_relative "lib/job_freshness/version"

Gem::Specification.new do |spec|
  spec.name = "job_freshness"
  spec.version = JobFreshness::VERSION
  spec.authors = ["Aminakhan7"]
  spec.email = ["178147641+Aminakhan7@users.noreply.github.com"]

  spec.summary = "Business-state-aware background jobs for Ruby on Rails."
  spec.description = <<~DESC.tr("\n", " ").strip
    JobFreshness captures keyed HMAC fingerprints of selected record attributes when an
    ActiveJob is enqueued and compares them with the persisted state right before the job
    runs. Stale jobs (e.g. a confirmation email for an order that was cancelled in the
    meantime) are skipped in enforce mode or reported in monitor mode.
  DESC
  spec.homepage = "https://github.com/Aminakhan7/job_freshness"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  # Explicit file list: packaging does not depend on Git state, and demo/, spec/,
  # benchmark/ and CI files are never shipped.
  spec.files = Dir.glob("lib/**/*.rb", base: __dir__) +
               %w[README.md CHANGELOG.md LICENSE.txt ARCHITECTURE.md]
  spec.require_paths = ["lib"]

  spec.add_dependency "activejob", ">= 7.1", "< 9"
  spec.add_dependency "activesupport", ">= 7.1", "< 9"
  spec.add_dependency "globalid", ">= 1.0"
end
