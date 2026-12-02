# frozen_string_literal: true

module JobFreshness
  # Include in an ActiveJob class and declare the attributes to watch:
  #
  #   class OrderConfirmationJob < ApplicationJob
  #     include JobFreshness::Guard
  #     watch_changes :status, record_arg: 0
  #   end
  #
  # Integration points (all public ActiveJob APIs, no monkey patches):
  # * #serialize   - captures the snapshot once, the first time the job is serialized.
  #                  Adapters always serialize, so this also covers perform_all_later and
  #                  enqueue-after-commit. Deserialized jobs (retries) keep their original
  #                  snapshot and never recapture.
  # * #deserialize - restores the snapshot from the payload.
  # * around_perform (prepended) - checks freshness after ActiveJob deserialized the
  #                  arguments and BEFORE every other perform callback, including callbacks
  #                  inherited from parent classes; a skipped job runs none of them.
  # * #perform_now - handles DeserializationError caused by a deleted watched record,
  #                  which ActiveJob raises before any perform callback runs.
  module Guard
    extend ActiveSupport::Concern

    Watch = Struct.new(:attributes, :record_arg)

    included do
      unless self <= ActiveJob::Base
        raise ConfigurationError, "JobFreshness::Guard can only be included in ActiveJob::Base subclasses"
      end

      class_attribute :job_freshness_watch, instance_accessor: false, instance_predicate: false, default: nil
      # prepend: run before callbacks already defined (e.g. inherited from ApplicationJob).
      set_callback :perform, :around, :job_freshness_check, prepend: true
    end

    class_methods do
      def watch_changes(*attributes, record_arg: 0)
        names = attributes.flatten.map do |attr|
          unless (attr.is_a?(Symbol) || attr.is_a?(String)) && !attr.to_s.strip.empty?
            raise ConfigurationError, "watch_changes attributes must be non-empty Symbols or Strings (got #{attr.inspect})"
          end

          attr.to_s
        end.uniq
        raise ConfigurationError, "watch_changes requires at least one attribute" if names.empty?

        unless (record_arg.is_a?(Integer) && record_arg >= 0) || record_arg.is_a?(Symbol)
          raise ConfigurationError,
                "record_arg must be a non-negative Integer position or a keyword Symbol (got #{record_arg.inspect})"
        end

        self.job_freshness_watch = Watch.new(names.freeze, record_arg).freeze
      end
    end

    def serialize
      data = super
      if job_freshness_deserialized?
        return data unless job_freshness_metadata_present?

        return data.merge(Serialization::KEY => job_freshness_metadata)
      end

      watch = self.class.job_freshness_watch
      return data unless watch

      metadata = job_freshness_metadata_for_payload(watch)
      metadata ? data.merge(Serialization::KEY => metadata) : data
    end

    def deserialize(job_data)
      super
      @job_freshness_deserialized = true
      @job_freshness_metadata_present = job_data.key?(Serialization::KEY)
      @job_freshness_metadata = job_data[Serialization::KEY]
    end

    def perform_now
      super
    rescue ActiveJob::DeserializationError => e
      raise unless Guard.discard_missing_record?(self, e)

      nil
    end

    # Raw metadata from the payload (or captured at serialization).
    def job_freshness_metadata = @job_freshness_metadata

    # True when this instance was rebuilt from a payload (i.e. it was enqueued).
    def job_freshness_deserialized? = @job_freshness_deserialized == true

    def job_freshness_metadata_present? = @job_freshness_metadata_present == true

    private

    def job_freshness_metadata_for_payload(watch)
      return @job_freshness_metadata if @job_freshness_metadata
      return nil unless JobFreshness.enabled?

      @job_freshness_metadata = Guard.capture(self, watch)
    end

    def job_freshness_check
      watch = self.class.job_freshness_watch
      return yield unless watch && JobFreshness.enabled?

      decision = Guard.evaluate(self, watch)
      Instrumentation.decision(self, decision)
      case decision.action
      when :perform then yield
      when :skip then nil
      else raise decision.exception
      end
    end

    class << self
      # Builds payload metadata. Enforce mode raises on failure; monitor mode records an
      # "unavailable" marker so a later switch to enforce never silently trusts the job.
      def capture(job, watch)
        config = JobFreshness.configuration
        begin
          record = RecordResolver.extract(job.arguments, watch.record_arg)
          snapshot = Snapshot.capture(record: record, attributes: watch.attributes, key: config.keyring.current)
          Instrumentation.snapshot(job, status: :captured, gid: snapshot.gid, attributes: snapshot.attributes)
          Serialization.dump(snapshot)
        rescue StandardError => e
          Instrumentation.snapshot(job, status: :unavailable, attributes: watch.attributes, reason: e.class.name)
          raise_capture_error(e) if config.enforce?
          Serialization.dump_unavailable(e.class.name)
        end
      end

      def evaluate(job, watch)
        return Decision.build(:not_enqueued) unless job.job_freshness_deserialized?
        return Decision.build(:legacy, reason: :missing_snapshot) unless job.job_freshness_metadata_present?

        snapshot = Serialization.load(job.job_freshness_metadata)
        key = JobFreshness.configuration.keyring.find(snapshot.key_id)
        return invalid(:unknown_key, snapshot) unless key
        return invalid(:integrity_check_failed, snapshot) unless snapshot.seal_valid?(key)

        record = RecordResolver.extract(job.arguments, watch.record_arg)
        return invalid(:record_mismatch, snapshot) unless RecordResolver.global_id(record) == snapshot.gid

        compare_with_watch_list(snapshot, record, key, watch)
      rescue RecordMissingError
        record_missing_decision(snapshot)
      rescue Serialization::InvalidMetadata => e
        Decision.build(:invalid, reason: e.reason)
      rescue JobFreshness::Error => e
        Decision.build(:invalid, reason: error_reason(e), gid: snapshot&.gid)
      rescue StandardError => e
        Decision.build(:error, reason: e.class.name, error: e, gid: snapshot&.gid)
      end

      # Called when ActiveJob could not deserialize arguments and no rescue_from handled it.
      def discard_missing_record?(job, error)
        watch = job.class.job_freshness_watch
        return false unless watch && JobFreshness.enabled? && job.job_freshness_deserialized?

        begin
          snapshot = Serialization.load(job.job_freshness_metadata)
          key = JobFreshness.configuration.keyring.find(snapshot.key_id)
          return false unless key && snapshot.seal_valid?(key)
        rescue StandardError
          # Preserve the original deserialization error if verification fails.
          return false
        end

        decision =
          if RecordResolver.missing_record_error?(error, snapshot.gid)
            Decision.build(:record_missing, reason: :record_not_found, gid: snapshot.gid, error: error)
          else
            # Infrastructure failure (e.g. database unavailable): never stale, always re-raised.
            Decision.build(:error, action: :raise, reason: error.cause&.class&.name || error.class.name,
                                   gid: snapshot.gid, error: error)
          end
        Instrumentation.decision(job, decision)
        decision.skip?
      end

      private

      # Watch-list drift policy (the job class's watch_changes changed after enqueue):
      # * attributes no longer watched are ignored;
      # * a confirmed change in a still-watched attribute is stale;
      # * otherwise, newly watched attributes have no baseline -> invalid(:watch_list_changed)
      #   (enforce raises, monitor performs and reports). Never silently "fresh".
      def compare_with_watch_list(snapshot, record, key, watch)
        compared = snapshot.attributes & watch.attributes
        added = watch.attributes - snapshot.attributes
        current = compared.empty? ? {} : RecordResolver.persisted_values(record, compared)
        changed = Comparator.changed_attributes(snapshot, current, key)
        if changed.any?
          Decision.build(:stale, gid: snapshot.gid, reason: :attributes_changed, changed_attributes: changed)
        elsif added.any?
          invalid(:watch_list_changed, snapshot)
        else
          Decision.build(:fresh, gid: snapshot.gid)
        end
      end

      # Row deleted after ActiveJob loaded it: enforce skips; monitor never blocks.
      def record_missing_decision(snapshot)
        action = JobFreshness.configuration.enforce? ? :skip : :perform
        Decision.build(:record_missing, action: action, reason: :record_not_found, gid: snapshot&.gid)
      end

      def invalid(reason, snapshot)
        Decision.build(:invalid, reason: reason, gid: snapshot.gid)
      end

      def error_reason(error)
        case error
        when UnknownAttributeError then :unknown_attribute
        when UnsupportedValueError then :unsupported_value
        when InvalidRecordError then :invalid_record
        when ConfigurationError then :configuration
        else :validation_failed
        end
      end

      # Enforce mode: the original error propagates unchanged (e.g. a database outage
      # keeps its class, so application retry/rescue logic still applies).
      def raise_capture_error(error)
        raise error
      end
    end
  end
end
