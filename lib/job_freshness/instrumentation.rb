# frozen_string_literal: true

module JobFreshness
  # ActiveSupport::Notifications events and structured log lines.
  #
  # Payloads contain identifiers and attribute NAMES only - never attribute values,
  # fingerprints, secrets or job arguments.
  module Instrumentation
    DECISION_EVENT = "decision.job_freshness"
    SNAPSHOT_EVENT = "snapshot.job_freshness"
    LOG_PREFIX = "[JobFreshness]"
    WARN_STATUSES = %i[stale record_missing].freeze
    ERROR_STATUSES = %i[invalid error].freeze

    module_function

    def decision(job, decision)
      payload = job_payload(job).merge(
        event: "decision",
        mode: decision.mode,
        status: decision.status,
        action: decision.action,
        reason: decision.reason,
        changed_attributes: decision.changed_attributes,
        record: record_label(decision.gid),
        error_class: decision.error&.class&.name
      ).compact
      publish(DECISION_EVENT, payload)
      log(decision_level(decision.status), payload)
      payload
    end

    def snapshot(job, status:, attributes:, gid: nil, reason: nil)
      payload = job_payload(job).merge(
        event: "snapshot", status: status, attributes: attributes, record: record_label(gid), reason: reason
      ).compact
      publish(SNAPSHOT_EVENT, payload)
      log(status == :captured ? JobFreshness.configuration.log_level : :error, payload)
      payload
    end

    # A failing subscriber must never change enqueue or execution behaviour. ActiveSupport
    # still delivers the event to every other subscriber before re-raising; we log the
    # failure (class names only) and continue.
    def publish(event, payload)
      ActiveSupport::Notifications.instrument(event, payload)
    rescue StandardError => e
      failures = e.respond_to?(:exceptions) ? e.exceptions.map { |x| x.class.name } : [e.class.name]
      log(:error, { event: "subscriber_error", notification: event, error_classes: failures,
                    job_class: payload[:job_class], job_id: payload[:job_id] },
          message: "notification subscriber failed")
    end

    def job_payload(job)
      { job_class: job.class.name, job_id: job.job_id, queue: job.queue_name, executions: job.executions }
    end

    # "Order#42" - model name and primary key only.
    def record_label(gid)
      match = gid&.match(Serialization::GID_PATTERN)
      match ? "#{match[1]}##{match[2]}" : nil
    end

    def decision_level(status)
      return :error if ERROR_STATUSES.include?(status)
      return :warn if WARN_STATUSES.include?(status)

      JobFreshness.configuration.log_level
    end

    def log(level, payload, message: nil)
      logger = JobFreshness.configuration.logger || ActiveJob::Base.logger
      return unless logger

      logger.public_send(level) { [LOG_PREFIX, message, JSON.generate(payload)].compact.join(" ") }
    rescue StandardError
      nil # logging must never change job behaviour
    end
  end
end
