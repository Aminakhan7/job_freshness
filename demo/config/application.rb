# frozen_string_literal: true

require_relative "boot"

require "rails"
require "active_model/railtie"
require "active_record/railtie"
require "active_job/railtie"

Bundler.require(*Rails.groups)

module JobFreshnessDemo
  class Application < Rails::Application
    config.load_defaults 8.1
    config.eager_load = false
    config.time_zone = "UTC"
    config.active_job.queue_adapter = :sidekiq
  end
end
