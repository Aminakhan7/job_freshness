# frozen_string_literal: true

require "json"
require "openssl"
require "active_support"
require "active_support/time"
require "active_support/notifications"
require "active_support/security_utils"
require "active_support/key_generator"
require "active_job"
require "globalid"

require_relative "job_freshness/version"
require_relative "job_freshness/errors"
require_relative "job_freshness/fingerprint"
require_relative "job_freshness/configuration"
require_relative "job_freshness/snapshot"
require_relative "job_freshness/serialization"
require_relative "job_freshness/record_resolver"
require_relative "job_freshness/comparator"
require_relative "job_freshness/decision"
require_relative "job_freshness/instrumentation"
require_relative "job_freshness/guard"
require_relative "job_freshness/railtie" if defined?(Rails::Railtie)

# JobFreshness - business-state-aware background jobs for Ruby on Rails.
#
# See README.md for usage and ARCHITECTURE.md for design details.
module JobFreshness
  class << self
    def configuration
      @configuration ||= Configuration.new
    end

    # Atomic: the block works on a copy that replaces the current configuration only
    # if every setting is valid. A failing block leaves the current configuration intact.
    def configure
      candidate = configuration.dup
      yield candidate
      candidate.validate!
      @configuration = candidate
    end

    # Restores defaults. Intended for tests. The framework-provided default secret
    # (see default_secret_provider) survives a reset.
    def reset_configuration!
      @configuration = Configuration.new
    end

    # Secret source used when no explicit config.secret / config.secret_provider is set.
    # The Railtie sets this to a key derived from Rails' secret_key_base.
    attr_reader :default_secret_provider

    def default_secret_provider=(callable)
      raise ConfigurationError, "default_secret_provider must respond to #call" unless callable.nil? || callable.respond_to?(:call)

      @default_secret_provider = callable
      configuration.reset_keyring!
    end

    # Convenience: JobFreshness.derive_secret(Rails.application.secret_key_base)
    def derive_secret(secret_key_base) = Fingerprint.derive_secret(secret_key_base)

    def enabled?
      configuration.enabled
    end
  end
end
