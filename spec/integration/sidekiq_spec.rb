# frozen_string_literal: true

require "sidekiq"
# Sidekiq 7 defines its ActiveJob wrapper in the Rails integration.
require "sidekiq/rails" if Gem.loaded_specs.fetch("sidekiq").version < Gem::Version.new("8")
# Load Sidekiq's adapter explicitly when Rails also ships a file with this name.
require File.join(Gem.loaded_specs.fetch("sidekiq").full_gem_path,
                  "lib/active_job/queue_adapters/sidekiq_adapter")
require "sidekiq/api"
require "sidekiq/testing"

class SidekiqConfirmationJob < ActiveJob::Base
  include JobFreshness::Guard
  self.queue_adapter = :sidekiq
  queue_as "job_freshness_spec"
  watch_changes :status

  def perform(order) = Performed.record(self, order.id)
end

class SidekiqFlakyJob < SidekiqConfirmationJob
  retry_on TransientError, wait: 0, attempts: 3

  def perform(order)
    raise TransientError, "simulated" if executions == 1

    super
  end
end

# Uses Sidekiq's real client (strict JSON args) and the configured adapter's wrapper,
# with Sidekiq::Testing's in-memory queue instead of Redis.
RSpec.describe "Sidekiq adapter (Sidekiq::Testing fake mode)" do
  let!(:order) { create_order }
  let(:wrapper) { SidekiqConfirmationJob.queue_adapter.class::JobWrapper }

  around { |example| Sidekiq::Testing.fake! { example.run } }
  before { Sidekiq::Job.clear_all }

  it "executes fresh jobs and skips stale ones" do
    SidekiqConfirmationJob.perform_later(order)
    SidekiqConfirmationJob.perform_later(order)
    jobs = wrapper.jobs
    expect(jobs.size).to eq(2)
    expect(jobs.first["args"].first["job_freshness"]).to include("v" => 1, "fp" => hash_including("status"))

    wrapper.perform_one
    order.update!(status: "cancelled")
    wrapper.perform_one
    expect(Performed.jobs).to eq(["SidekiqConfirmationJob"])
    expect(EventLog.decisions.map { |d| d[:status] }).to eq(%i[fresh stale])
  end

  it "preserves the snapshot through ActiveJob retries re-enqueued via Sidekiq" do
    SidekiqFlakyJob.perform_later(order)
    original = wrapper.jobs.first["args"].first["job_freshness"]
    wrapper.perform_one # fails, retry_on re-enqueues
    retried = wrapper.jobs.first["args"].first
    expect(retried["job_freshness"]).to eq(original)
    expect(retried["executions"]).to eq(1)
    order.update!(status: "cancelled")
    wrapper.drain
    expect(Performed.calls).to be_empty
  end

  it "captures snapshots for perform_all_later (push_bulk)" do
    ActiveJob.perform_all_later([SidekiqConfirmationJob.new(order), SidekiqConfirmationJob.new(order)])
    expect(wrapper.jobs.map { |j| j["args"].first["job_freshness"] }).to contain_exactly(include("fp"), include("fp"))
  end

  it "skips deleted records in enforce mode" do
    SidekiqConfirmationJob.perform_later(order)
    order.destroy!
    expect { wrapper.drain }.not_to raise_error
    expect(last_decision[:status]).to eq(:record_missing)
  end
end

class SidekiqDelayedRetryJob < SidekiqConfirmationJob
  retry_on TransientError, wait: 2, attempts: 3

  def perform(order)
    raise TransientError, "simulated" if executions == 1

    super
  end
end

# REAL Sidekiq: an embedded Sidekiq server (Sidekiq::Launcher with fetcher, scheduled-set
# poller and processor threads) consumes jobs from Redis. Runs only when REDIS_URL points
# at a DEDICATED, DISPOSABLE Redis (this group clears its own queue and sorted sets).
RSpec.describe "Sidekiq worker with real Redis (embedded server)", if: ENV["REDIS_URL"] do
  QUEUE_NAME = "job_freshness_spec"
  TIMEOUT = 30

  before(:context) do
    @server = Sidekiq.configure_embed do |config|
      # Sidekiq reads REDIS_URL when the shared client pool is first created.
      config.queues = [QUEUE_NAME]
      config.concurrency = 1
      config.average_scheduled_poll_interval = 1
      config.logger.level = Logger::WARN
    end
    # The scheduled poller and retry middleware run on background threads.
    Sidekiq::Testing.disable!
    @server.run
  end

  after(:context) do
    @server&.stop
  ensure
    Sidekiq::Testing.fake!
  end

  before do
    Sidekiq::Queue.new(QUEUE_NAME).clear
    Sidekiq::ScheduledSet.new.clear
    Sidekiq::RetrySet.new.clear
  end

  def wait_for(label)
    deadline = Time.now + TIMEOUT
    sleep 0.2 until yield || Time.now > deadline
    raise "timed out after #{TIMEOUT}s waiting for #{label}" unless yield
  end

  def scheduled_metadata
    Sidekiq::ScheduledSet.new.map { |entry| entry.args.first["job_freshness"] }
  end

  it "executes fresh jobs and skips stale ones through Redis and a running worker" do
    fresh = create_order
    stale = create_order
    SidekiqConfirmationJob.set(wait: 2).perform_later(fresh)
    SidekiqConfirmationJob.set(wait: 2).perform_later(stale)
    expect(scheduled_metadata).to all(include("fp")) # snapshot stored in Redis
    stale.update!(status: "cancelled")

    wait_for("2 decisions and fresh job completion") { EventLog.decisions.size >= 2 && Performed.calls.any? }
    expect(EventLog.decisions.map { |d| [d[:record], d[:status]] })
      .to contain_exactly(["Order##{fresh.id}", :fresh], ["Order##{stale.id}", :stale])
    expect(Performed.calls.map(&:last)).to eq([fresh.id])
  end

  it "preserves the original snapshot across a real retry and skips it when stale" do
    order = create_order
    SidekiqDelayedRetryJob.perform_later(order)
    wait_for("first attempt") { EventLog.decisions.any? }
    wait_for("retry scheduled") { scheduled_metadata.any? }
    retried = Sidekiq::ScheduledSet.new.first.args.first
    expect(retried["executions"]).to eq(1)
    expect(retried["job_freshness"]).to include("fp")
    original_seal = retried["job_freshness"]["seal"]

    order.update!(status: "cancelled")
    wait_for("retry decision") { EventLog.decisions.size >= 2 }
    expect(EventLog.decisions.map { |d| d[:status] }).to eq(%i[fresh stale])
    expect(EventLog.decisions.last[:executions]).to eq(2)
    expect(original_seal).to match(JobFreshness::Fingerprint::HEX_PATTERN)
    expect(Performed.calls).to be_empty
  end

  it "discards jobs whose watched record was deleted" do
    order = create_order
    SidekiqConfirmationJob.set(wait: 2).perform_later(order)
    order.destroy!
    wait_for("decision") { EventLog.decisions.any? }
    expect(EventLog.decisions.last).to include(status: :record_missing, action: :skip)
    expect(Sidekiq::RetrySet.new.size).to eq(0)
  end
end
