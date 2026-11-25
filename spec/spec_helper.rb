# frozen_string_literal: true

require "logger"
require "stringio"
require "securerandom"
require "active_record"
require "job_freshness"

# Same wiring the ActiveJob Railtie performs inside a Rails app.
ActiveJob::Base.include(ActiveJob::EnqueueAfterTransactionCommit) if defined?(ActiveJob::EnqueueAfterTransactionCommit)
ActiveJob::Base.logger = Logger.new(nil)

Dir[File.join(__dir__, "support", "**", "*.rb")].sort.each { |file| require file }

TEST_SECRET = "test-secret-0123456789abcdefghijklmnopqrstuvwxyz"
OTHER_SECRET = "other-secret-ZYXWVUTSRQPONMLKJIHGFEDCBA9876543210"

RSpec.configure do |config|
  config.disable_monkey_patching!
  config.example_status_persistence_file_path = "tmp/.rspec_status"
  config.order = :random
  Kernel.srand config.seed

  config.expect_with(:rspec) { |c| c.syntax = :expect }
  config.include JobHelpers

  config.before do
    JobFreshness.reset_configuration!
    JobFreshness.configure do |c|
      c.secret = TEST_SECRET
      c.mode = :enforce
      c.logger = TestLog.logger
    end
    TestLog.clear
    EventLog.clear
    Performed.clear
    QUEUE.clear
    TestDatabase.clean
  end
end
