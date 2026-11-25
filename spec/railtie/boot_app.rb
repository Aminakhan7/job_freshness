# frozen_string_literal: true

# Boots a minimal Rails application in a separate process (Rails::Application is a
# process-wide singleton) and prints JobFreshness' secret wiring as JSON.
require "logger"
require "json"
require "rails"
require "active_job/railtie"
require "job_freshness"

class RailtieCheckApp < Rails::Application
  config.eager_load = false
  config.logger = Logger.new(nil)
  config.secret_key_base = ENV.fetch("CHECK_SECRET_KEY_BASE")
end
Rails.application.initialize!

kid = ->(secret) { JobFreshness::Fingerprint.key_id(secret) }
expected = kid.call(JobFreshness::Fingerprint.derive_secret(ENV.fetch("CHECK_SECRET_KEY_BASE")))
result = {
  railtie_loaded: defined?(JobFreshness::Railtie) ? true : false,
  expected_kid: expected,
  current_kid: JobFreshness.configuration.keyring.current.id
}

JobFreshness.reset_configuration!
result[:after_reset_kid] = JobFreshness.configuration.keyring.current.id

old_base = ENV.fetch("CHECK_OLD_SECRET_KEY_BASE")
JobFreshness.configure { |c| c.previous_secret_key_bases = [old_base] }
result[:previous_kid_found] = !JobFreshness.configuration.keyring.find(kid.call(JobFreshness::Fingerprint.derive_secret(old_base))).nil?
result[:current_kid_after_rotation_config] = JobFreshness.configuration.keyring.current.id

JobFreshness.configure { |c| c.secret = "explicit-secret-0123456789abcdefghijklmn" }
result[:explicit_wins] = JobFreshness.configuration.keyring.current.id == kid.call("explicit-secret-0123456789abcdefghijklmn")

puts JSON.generate(result)
