# frozen_string_literal: true

module JobFreshness
  # Rails integration: unless the app sets config.secret (or config.secret_provider),
  # the fingerprint secret is derived from secret_key_base via
  # JobFreshness::Fingerprint.derive_secret. It is stable across restarts and processes
  # as long as secret_key_base is stable, and survives JobFreshness.reset_configuration!.
  #
  # Rotating secret_key_base: list the old value(s) in config.previous_secret_key_bases
  # until all jobs enqueued before the rotation have run.
  class Railtie < ::Rails::Railtie
    initializer "job_freshness.secret_provider" do |app|
      JobFreshness.default_secret_provider = -> { JobFreshness::Fingerprint.derive_secret(app.secret_key_base) }
    end
  end
end
