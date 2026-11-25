# frozen_string_literal: true

# Smoke test for an INSTALLED job_freshness gem (not the source tree).
#   GEM_HOME=<isolated dir> GEM_PATH=<isolated dir> ruby benchmark/installed_smoke.rb
gem "job_freshness", "0.1.0"
require "logger"
require "active_record"
require "job_freshness"

spec = Gem.loaded_specs.fetch("job_freshness")
puts "loaded job_freshness #{JobFreshness::VERSION} from #{spec.full_gem_path}"
abort "FAIL: loaded from source tree" if spec.full_gem_path.include?("job_freshness/lib")

ActiveJob::Base.logger = Logger.new(nil)
ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
ActiveRecord::Migration.verbose = false
ActiveRecord::Base.include(GlobalID::Identification)
GlobalID.app = "smoke"
ActiveRecord::Schema.define { create_table(:orders) { |t| t.string :status } }
class Order < ActiveRecord::Base; end

class Adapter < ActiveJob::QueueAdapters::AbstractAdapter
  def initialize = (super; @q = [])
  def enqueue(job) = @q << JSON.generate(job.serialize)
  def enqueue_at(job, _ts) = enqueue(job)
  def drain
    ActiveJob::Base.execute(JSON.parse(@q.shift)) while @q.any?
  end
end
ActiveJob::Base.queue_adapter = (ADAPTER = Adapter.new)

RAN = []
class ConfirmJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status
  def perform(order) = RAN << order.id
end

JobFreshness.configure { |c| c.secret = "smoke-secret-0123456789abcdefghijklmnop"; c.mode = :enforce; c.logger = Logger.new(nil) }
fresh = Order.create!(status: "confirmed")
stale = Order.create!(status: "confirmed")
ConfirmJob.perform_later(fresh)
ConfirmJob.perform_later(stale)
stale.update!(status: "cancelled")
ADAPTER.drain
ok = RAN == [fresh.id]
puts "fresh executed, stale skipped: #{ok ? 'PASS' : "FAIL (ran=#{RAN})"}"
exit(ok ? 0 : 1)
