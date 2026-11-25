# frozen_string_literal: true

module JobFreshness
  # Global settings. Defaults are conservative: enabled, monitor mode.
  #
  # Every setter validates BEFORE assigning, so an invalid value never replaces a valid one.
  # JobFreshness.configure applies a whole block atomically (see JobFreshness.configure).
  class Configuration
    MODES = %i[monitor enforce].freeze
    STALE_ACTIONS = %i[skip raise].freeze
    MISSING_SNAPSHOT_ACTIONS = %i[perform skip raise].freeze
    LOG_LEVELS = %i[debug info warn error].freeze

    attr_reader :enabled, :mode, :on_stale, :on_missing_snapshot, :log_level, :previous_secrets,
                :previous_secret_key_bases, :secret_provider
    attr_accessor :logger

    def initialize
      @enabled = true
      @mode = :monitor
      @on_stale = :skip
      @on_missing_snapshot = :perform
      @log_level = :info
      @logger = nil
      @secret = nil
      @secret_provider = nil
      @previous_secrets = [].freeze
      @previous_secret_key_bases = [].freeze
      @keyring = nil
    end

    def initialize_copy(source)
      super
      @keyring = nil
    end

    def enabled=(value)
      raise ConfigurationError, "enabled must be true or false" unless [true, false].include?(value)

      @enabled = value
    end

    def mode=(value)
      @mode = coerce(value, MODES, "mode")
    end

    def on_stale=(value)
      @on_stale = coerce(value, STALE_ACTIONS, "on_stale")
    end

    def on_missing_snapshot=(value)
      @on_missing_snapshot = coerce(value, MISSING_SNAPSHOT_ACTIONS, "on_missing_snapshot")
    end

    def log_level=(value)
      @log_level = coerce(value, LOG_LEVELS, "log_level")
    end

    # Explicit HMAC secret (>= 32 bytes, or nil to fall back to the provider).
    # Must be stable across restarts and processes.
    def secret=(value)
      unless value.nil? || Fingerprint.valid_secret?(value)
        raise ConfigurationError, "secret must be a String of at least #{Fingerprint::MIN_SECRET_BYTES} bytes"
      end

      @secret = value
      reset_keyring!
    end

    # Custom lazily-evaluated secret source. Takes precedence over
    # JobFreshness.default_secret_provider (set by the Railtie).
    def secret_provider=(callable)
      raise ConfigurationError, "secret_provider must respond to #call" unless callable.nil? || callable.respond_to?(:call)

      @secret_provider = callable
      reset_keyring!
    end

    # Raw secrets still accepted when verifying snapshots captured before a rotation.
    def previous_secrets=(values)
      list = Array(values)
      unless list.all? { |s| Fingerprint.valid_secret?(s) }
        raise ConfigurationError, "previous_secrets must be Strings of at least #{Fingerprint::MIN_SECRET_BYTES} bytes"
      end

      @previous_secrets = list.map { |s| s.dup.freeze }.freeze
      reset_keyring!
    end

    # Previous Rails secret_key_base values; each is derived like the current one
    # (Fingerprint.derive_secret) and accepted for verification only.
    def previous_secret_key_bases=(values)
      list = Array(values)
      list.each { |base| Fingerprint.derive_secret(base) } # validates
      @previous_secret_key_bases = list.map { |s| s.dup.freeze }.freeze
      reset_keyring!
    end

    def enforce? = mode == :enforce

    def monitor? = mode == :monitor

    def keyring
      @keyring ||= Fingerprint::Keyring.new(resolve_secret, all_previous_secrets)
    end

    def reset_keyring!
      @keyring = nil
    end

    # Setters already validate; this re-checks the explicit secret material together.
    def validate!
      Fingerprint::Keyring.new(@secret, all_previous_secrets) if @secret
      self
    end

    def inspect
      "#<JobFreshness::Configuration enabled=#{enabled} mode=#{mode} on_stale=#{on_stale} " \
        "on_missing_snapshot=#{on_missing_snapshot} log_level=#{log_level} secret=[FILTERED]>"
    end
    alias_method :to_s, :inspect

    private

    def all_previous_secrets
      previous_secrets + previous_secret_key_bases.map { |base| Fingerprint.derive_secret(base) }
    end

    def resolve_secret
      provider = @secret_provider || JobFreshness.default_secret_provider
      value = @secret || provider&.call
      return value unless value.nil?

      raise ConfigurationError,
            "JobFreshness secret is not configured. Set config.secret (>= 32 bytes) or load the Railtie."
    end

    def coerce(value, allowed, name)
      symbol = value.respond_to?(:to_sym) ? value.to_sym : value
      return symbol if allowed.include?(symbol)

      raise ConfigurationError, "#{name} must be one of #{allowed.map(&:inspect).join(', ')} (got #{value.inspect})"
    end
  end
end
