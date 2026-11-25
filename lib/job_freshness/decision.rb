# frozen_string_literal: true

module JobFreshness
  # Outcome of a freshness check and the action derived from it.
  #
  #   status          enforce                    monitor
  #   --------------  -------------------------  --------------------------
  #   fresh           perform                    perform
  #   not_enqueued    perform (direct perform_now; nothing can be stale)
  #   stale           on_stale (:skip | :raise)  perform (reported)
  #   record_missing  skip                       raise (ActiveJob default) when GlobalID
  #                                              fails; perform if the row vanished after load
  #   legacy          on_missing_snapshot        perform
  #   invalid         raise ValidationError      perform (reported)
  #   error           raise original error       perform (reported)
  class Decision
    STATUSES = %i[fresh stale record_missing not_enqueued legacy invalid error].freeze

    attr_reader :status, :action, :mode, :reason, :changed_attributes, :error, :gid

    def self.build(status, config: JobFreshness.configuration, action: nil, **attributes)
      new(status: status, mode: config.mode, action: action || action_for(status, config), **attributes)
    end

    def self.action_for(status, config)
      enforce = config.enforce?
      case status
      when :fresh, :not_enqueued then :perform
      when :stale then enforce ? config.on_stale : :perform
      when :record_missing then enforce ? :skip : :raise
      when :legacy then enforce ? config.on_missing_snapshot : :perform
      when :invalid, :error then enforce ? :raise : :perform
      else raise ArgumentError, "unknown decision status #{status.inspect}"
      end
    end

    def initialize(status:, action:, mode:, reason: nil, changed_attributes: [], error: nil, gid: nil)
      raise ArgumentError, "unknown decision status #{status.inspect}" unless STATUSES.include?(status)

      @status = status
      @action = action
      @mode = mode
      @reason = reason
      @changed_attributes = changed_attributes.dup.freeze
      @error = error
      @gid = gid
      freeze
    end

    def perform? = action == :perform

    def skip? = action == :skip

    def raise? = action == :raise

    # Exception raised when action is :raise.
    def exception
      case status
      when :stale
        StaleJobError.new("stale job: watched attributes changed (#{changed_attributes.join(', ')})",
                          changed_attributes: changed_attributes)
      when :error, :record_missing
        error || ValidationError.new("job freshness could not be validated (#{reason || status})", reason: reason || status)
      when :legacy
        ValidationError.new("job has no freshness snapshot (enqueued before JobFreshness or while disabled)",
                            reason: :missing_snapshot)
      else
        ValidationError.new("job freshness could not be validated (#{reason})", reason: reason)
      end
    end
  end
end
