# frozen_string_literal: true

module JobFreshness
  # Base class for every error raised by JobFreshness.
  # Messages never contain monitored attribute values.
  class Error < StandardError; end

  # Invalid global configuration or invalid `watch_changes` declaration.
  class ConfigurationError < Error; end

  # A snapshot could not be captured when the job was serialized (enqueue time).
  class SnapshotError < Error; end

  # The record argument is missing, of an unsupported type, unsaved or destroyed.
  class InvalidRecordError < SnapshotError; end

  # The record's row no longer exists in the database.
  class RecordMissingError < InvalidRecordError; end

  # A watched attribute does not exist on the model or is not a database column.
  class UnknownAttributeError < SnapshotError; end

  # A watched attribute holds a value type that cannot be canonicalized.
  class UnsupportedValueError < SnapshotError; end

  # Freshness could not be validated at perform time (enforce mode).
  # Raised for corrupted / unsupported / unverifiable metadata, unknown keys, etc.
  # This is NOT a statement that business state changed.
  class ValidationError < Error
    attr_reader :reason

    def initialize(message = nil, reason: nil)
      super(message)
      @reason = reason
    end
  end

  # Raised instead of skipping when `config.on_stale = :raise`.
  class StaleJobError < Error
    attr_reader :changed_attributes

    def initialize(message = nil, changed_attributes: [])
      super(message)
      @changed_attributes = changed_attributes
    end
  end
end
