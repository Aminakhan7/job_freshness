# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# CI can pin a Rails series, e.g. RAILS_VERSION=7.2
rails_version = ENV.fetch("RAILS_VERSION", nil)
rails_requirement = rails_version ? ["~> #{rails_version}.0"] : [">= 7.1", "< 9"]

gem "activejob", *rails_requirement
gem "activerecord", *rails_requirement
gem "activesupport", *rails_requirement
gem "railties", *rails_requirement # Railtie spec only (separate process); not a runtime dependency

# Older ActiveSupport JSON encoders pass quirks_mode, removed in JSON 3.
gem "json", "< 3" if rails_version && Gem::Version.new(rails_version) < Gem::Version.new("8.1")

gem "rake", "~> 13.0"
gem "rspec", "~> 3.13"
gem "sidekiq", ">= 7.3" # 7.3+ ships Sidekiq::ActiveJob::Wrapper and configure_embed
gem "sqlite3", rails_version == "7.1" ? "~> 1.4" : ">= 1.6"
gem "tzinfo-data", platforms: %i[windows jruby]

# PostgreSQL compatibility run: BUNDLE_WITH=postgres DATABASE_URL=postgres://...
group :postgres, optional: true do
  gem "pg", ">= 1.5"
end
