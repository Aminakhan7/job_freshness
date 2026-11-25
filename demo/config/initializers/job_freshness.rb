# frozen_string_literal: true

JobFreshness.configure do |config|
  config.enabled = ENV.fetch("JOB_FRESHNESS_ENABLED", "true") == "true"
  config.mode = ENV.fetch("JOB_FRESHNESS_MODE", "enforce")
  config.on_stale = :skip
  config.log_level = :info
  # Without JOB_FRESHNESS_SECRET the Railtie derives a stable key from secret_key_base
  # (in development: tmp/local_secret.txt, shared by the app and Sidekiq processes).
  config.secret = ENV["JOB_FRESHNESS_SECRET"] if ENV["JOB_FRESHNESS_SECRET"].present?
end

# Persist every freshness decision so scenarios can be verified from the database.
ActiveSupport::Notifications.subscribe(JobFreshness::Instrumentation::DECISION_EVENT) do |event|
  payload = event.payload
  FreshnessEvent.create!(
    job_class: payload[:job_class],
    job_id: payload[:job_id],
    executions: payload[:executions],
    status: payload[:status].to_s,
    action: payload[:action].to_s,
    mode: payload[:mode].to_s,
    reason: payload[:reason]&.to_s,
    changed_attrs: Array(payload[:changed_attributes]).join(","),
    record: payload[:record]
  )
end
