# frozen_string_literal: true

module Performed
  @calls = []

  class << self
    attr_reader :calls

    def record(job, *details) = @calls << [job.class.name, job.executions, *details]

    def clear = @calls.clear

    def jobs = @calls.map(&:first)
  end
end

module TestLog
  @io = StringIO.new

  class << self
    def logger
      @logger ||= Logger.new(@io).tap { |l| l.level = Logger::DEBUG }
    end

    def output = @io.string

    def clear
      @io.truncate(0)
      @io.rewind
    end
  end
end

module EventLog
  @events = []

  class << self
    attr_reader :events

    def clear = @events.clear

    def decisions = @events.select { |name, _| name == JobFreshness::Instrumentation::DECISION_EVENT }.map(&:last)

    def snapshots = @events.select { |name, _| name == JobFreshness::Instrumentation::SNAPSHOT_EVENT }.map(&:last)
  end
end

ActiveSupport::Notifications.subscribe(/\.job_freshness\z/) do |name, _start, _finish, _id, payload|
  EventLog.events << [name, payload]
end

module JobHelpers
  def create_order(**attrs)
    Order.create!({ status: "confirmed", payment_status: "paid", customer_email: "buyer@example.test",
                    notes: "n/a" }.merge(attrs))
  end

  def last_decision = EventLog.decisions.last

  def stored_metadata(index = 0) = QUEUE.payloads.fetch(index)[JobFreshness::Serialization::KEY]

  def configure(**settings)
    settings.each { |key, value| JobFreshness.configuration.public_send(:"#{key}=", value) }
  end
end
