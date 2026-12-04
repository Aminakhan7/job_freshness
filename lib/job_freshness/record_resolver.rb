# frozen_string_literal: true

module JobFreshness
  # Locates the watched record among job arguments and reads the watched columns
  # directly from the database (one uncached SELECT), at enqueue and at perform time.
  # The in-memory instance is only used for its class and primary key, so a stale
  # instance, unsaved edits or a query cache can never stand in for persisted state.
  module RecordResolver
    module_function

    def extract(arguments, record_arg)
      case record_arg
      when Integer
        if record_arg >= arguments.size
          raise InvalidRecordError,
                "record_arg #{record_arg} is out of range (job received #{arguments.size} argument(s))"
        end

        arguments[record_arg]
      when Symbol
        options = arguments.last
        unless options.is_a?(Hash) && options.key?(record_arg)
          raise InvalidRecordError, "keyword argument #{record_arg.inspect} was not passed to the job"
        end

        options[record_arg]
      else
        raise InvalidRecordError, "unsupported record_arg #{record_arg.class.name}"
      end
    end

    def global_id(record)
      validate!(record)
      record.to_global_id.to_s
    end

    def validate!(record)
      model = record.class
      supported = record.respond_to?(:to_global_id) && model.respond_to?(:unscoped) &&
                  model.respond_to?(:columns_hash) && model.respond_to?(:primary_key)
      unless supported
        raise InvalidRecordError,
              "unsupported record type #{model.name} (expected a persisted ActiveRecord model with GlobalID)"
      end
      if model.primary_key.is_a?(Array) || model.primary_key.nil?
        raise InvalidRecordError, "#{model.name}: composite or missing primary keys are not supported"
      end
      if record.respond_to?(:new_record?) && record.new_record?
        raise InvalidRecordError, "#{model.name} record must be persisted"
      end
      return unless record.respond_to?(:destroyed?) && record.destroyed?

      raise InvalidRecordError, "#{model.name} record has been destroyed"
    end

    # Current database values of the watched columns, type-cast exactly like loaded
    # attributes (enums, JSON, decimals, time zones). One uncached SELECT; bypasses
    # default scopes. Raises RecordMissingError when the row no longer exists.
    def persisted_values(record, attributes)
      validate!(record)
      model = record.class
      columns = attributes.map { |attr| column_for(model, attr) }
      rows = with_monitor_savepoint(model) do
        model.uncached do
          model.unscoped.where(model.primary_key => record.id).limit(1).pluck(*columns.map(&:to_sym))
        end
      end
      raise RecordMissingError, "#{model.name} record no longer exists in the database" if rows.empty?

      row = columns.size == 1 ? [rows.first] : rows.first
      attributes.zip(row).to_h
    end

    def with_monitor_savepoint(model)
      return yield unless JobFreshness.configuration.monitor?

      model.connection_pool.with_connection do |connection|
        if connection.adapter_name == "PostgreSQL" && connection.transaction_open?
          # Let the query error escape so ActiveRecord rolls back before Guard rescues it.
          connection.transaction(requires_new: true) { yield }
        else
          yield
        end
      end
    end
    private_class_method :with_monitor_savepoint

    def column_for(model, attr)
      name = model.respond_to?(:attribute_alias?) && model.attribute_alias?(attr) ? model.attribute_alias(attr) : attr
      return name if model.columns_hash.key?(name)

      if model.respond_to?(:attribute_names) && model.attribute_names.include?(attr)
        raise UnknownAttributeError, "#{model.name} attribute #{attr.inspect} is not a database column"
      end

      raise UnknownAttributeError, "#{model.name} has no attribute #{attr.inspect}"
    end

    # True only when ActiveJob failed to deserialize because the *watched* record
    # no longer exists. Connection errors and other causes return false.
    def missing_record_error?(error, gid_string)
      return false unless defined?(ActiveRecord::RecordNotFound)

      cause = error.cause
      return false unless cause.is_a?(ActiveRecord::RecordNotFound)

      gid = GlobalID.parse(gid_string)
      return false unless gid

      cause.model.to_s == gid.model_name && cause.id.to_s == gid.model_id.to_s
    end
  end
end
