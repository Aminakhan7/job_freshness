# frozen_string_literal: true

Rails.application.configure do
  config.enable_reloading = false
  config.eager_load = false
  config.log_level = :info
  config.active_support.deprecation = :stderr
  config.active_record.verbose_query_logs = false
end
