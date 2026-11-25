# frozen_string_literal: true

# Reproducible overhead measurement for JobFreshness.
#   bundle exec ruby benchmark/overhead.rb            (ITERATIONS=5000 by default)
#
# Uses SQLite in-memory and a JSON round-trip adapter (serialize -> JSON -> execute),
# so numbers include real ActiveJob serialization and GlobalID lookup.

require "bundler/setup"
require "logger"
require "active_record"
require "job_freshness"

ITERATIONS = Integer(ENV.fetch("ITERATIONS", 5000))

ActiveJob::Base.logger = Logger.new(nil)
ActiveRecord::Base.logger = nil
ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
ActiveRecord::Migration.verbose = false
ActiveRecord::Base.include(GlobalID::Identification)
GlobalID.app = "bench"
ActiveRecord::Schema.define do
  create_table(:orders) do |t|
    t.string :status
    t.string :payment_status
    t.text :notes
  end
end

class Order < ActiveRecord::Base; end

class InlineJsonAdapter < ActiveJob::QueueAdapters::AbstractAdapter
  attr_reader :last_json

  def enqueue(job)
    @last_json = JSON.generate(job.serialize)
    ActiveJob::Base.execute(JSON.parse(@last_json))
  end

  def enqueue_at(job, _timestamp) = enqueue(job)
end

ADAPTER = InlineJsonAdapter.new
ActiveJob::Base.queue_adapter = ADAPTER

class UnguardedJob < ActiveJob::Base
  def perform(order) = order.id
end

class GuardedJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status

  def perform(order) = order.id
end

class GuardedTwoAttrJob < GuardedJob
  watch_changes :status, :payment_status
end

JobFreshness.configure do |c|
  c.secret = "benchmark-secret-0123456789abcdefghijklmnop"
  c.mode = :enforce
  c.logger = Logger.new(nil)
end

ORDER = Order.create!(status: "confirmed", payment_status: "paid", notes: "x")
KEY = JobFreshness.configuration.keyring.current

def measure(label, iterations = ITERATIONS)
  200.times { yield } # warm-up
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  iterations.times { yield }
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
  per_op_us = elapsed / iterations * 1_000_000
  puts format("  %-48s %9.2f us/op", label, per_op_us)
  per_op_us
end

def queries_during
  count = 0
  sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
    count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name])
  end
  yield
  count
ensure
  ActiveSupport::Notifications.unsubscribe(sub)
end

puts "JobFreshness #{JobFreshness::VERSION} overhead benchmark"
puts "Ruby #{RUBY_VERSION} (#{RUBY_PLATFORM}), ActiveJob #{ActiveJob.version}, iterations=#{ITERATIONS}"
puts

puts "Component cost"
measure("Snapshot.capture (1 attribute)") { JobFreshness::Snapshot.capture(record: ORDER, attributes: %w[status], key: KEY) }
measure("Snapshot.capture (2 attributes)") do
  JobFreshness::Snapshot.capture(record: ORDER, attributes: %w[status payment_status], key: KEY)
end
snap = JobFreshness::Snapshot.capture(record: ORDER, attributes: %w[status payment_status], key: KEY)
values = { "status" => "confirmed", "payment_status" => "paid" }
measure("Comparator.changed_attributes (2 attributes)") { JobFreshness::Comparator.changed_attributes(snap, values, KEY) }
measure("seal verification") { snap.seal_valid?(KEY) }
puts

puts "Payload size (JSON bytes)"
sizes = { "unguarded" => UnguardedJob, "guarded, 1 attribute" => GuardedJob, "guarded, 2 attributes" => GuardedTwoAttrJob }
base_size = nil
sizes.each do |label, klass|
  klass.perform_later(ORDER)
  size = ADAPTER.last_json.bytesize
  base_size ||= size
  puts format("  %-48s %6d bytes (+%d)", label, size, size - base_size)
end
puts

puts "SQL queries per executed job (enqueue + execute, excluding schema/transaction)"
puts format("  %-48s %d", "unguarded", queries_during { UnguardedJob.perform_later(ORDER) })
puts format("  %-48s %d", "guarded", queries_during { GuardedJob.perform_later(ORDER) })
puts

puts "End-to-end enqueue + JSON round-trip + execute (median of 5 interleaved rounds)"
ROUNDS = 5
variants = {
  "unguarded job" => -> { UnguardedJob.perform_later(ORDER) },
  "guarded job (enabled, enforce)" => -> { GuardedJob.perform_later(ORDER) },
  "guarded job (gem disabled)" => lambda do
    JobFreshness.configuration.enabled = false
    GuardedJob.perform_later(ORDER)
    JobFreshness.configuration.enabled = true
  end
}
samples = Hash.new { |h, k| h[k] = [] }
$stdout = File.open(File::NULL, "w")
ROUNDS.times do
  variants.each do |label, work|
    GC.start
    samples[label] << measure(label, ITERATIONS / ROUNDS) { work.call }
  end
end
$stdout = STDOUT
medians = samples.transform_values { |v| v.sort[v.size / 2] }
medians.each { |label, us| puts format("  %-48s %9.2f us/op", label, us) }
unguarded, guarded, disabled = medians.values
puts
puts format("  guarded overhead vs unguarded:  %+.2f us/job (%+.1f%%)", guarded - unguarded, (guarded / unguarded - 1) * 100)
puts format("  disabled overhead vs unguarded: %+.2f us/job (%+.1f%%)", disabled - unguarded, (disabled / unguarded - 1) * 100)
