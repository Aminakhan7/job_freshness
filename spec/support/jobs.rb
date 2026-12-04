# frozen_string_literal: true

class TransientError < StandardError; end

class OrderConfirmationJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status, record_arg: 0

  def perform(order) = Performed.record(self, order.id)
end

class OrderFulfillmentJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status, :payment_status

  def perform(order) = Performed.record(self, order.id)
end

class SecondArgumentJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status, record_arg: 1

  def perform(label, order) = Performed.record(self, label, order.id)
end

class KeywordJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status, record_arg: :order

  def perform(note:, order:) = Performed.record(self, note, order.id)
end

class FlakyJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status
  retry_on TransientError, wait: 0, attempts: 3

  def perform(order)
    raise TransientError, "simulated failure" if executions == 1

    Performed.record(self, order.id)
  end
end

class ExplodingJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status

  def perform(_order) = raise(ArgumentError, "unrelated application failure")
end

class TypedJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :total, :priority, :ship_on, :confirmed_at, :metadata, :fulfillment

  def perform(order) = Performed.record(self, order.id)
end

class NilableJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :notes

  def perform(order) = Performed.record(self, order.id)
end

class WrappedJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :wrapped

  def perform(order) = Performed.record(self, order.id)
end

class UnknownAttributeJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :does_not_exist

  def perform(order) = Performed.record(self, order.id)
end

class OutOfRangeJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status, record_arg: 3

  def perform(order) = Performed.record(self, order.id)
end

class DiscardingJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status
  discard_on ActiveJob::DeserializationError

  def perform(order) = Performed.record(self, order.id)
end

class BaseGuardedJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status

  def perform(order) = Performed.record(self, order.id)
end

class InheritedJob < BaseGuardedJob; end

class OverridingChildJob < BaseGuardedJob
  include JobFreshness::Guard # re-including is a no-op
  watch_changes :payment_status
end

class GuardWithoutWatchJob < ActiveJob::Base
  include JobFreshness::Guard

  def perform(order) = Performed.record(self, order.id)
end

class UnguardedJob < ActiveJob::Base
  def perform(order) = Performed.record(self, order.id)
end

# enqueue_after_transaction_commit: Rails 7.2+ (boolean values from Rails 8.0).
DEFERRED_ENQUEUE_SUPPORTED = ActiveJob.gem_version >= Gem::Version.new("7.2")
BOOLEAN_ENQUEUE_POLICY = ActiveJob.gem_version >= Gem::Version.new("8.0")

class DeferredConfirmationJob < OrderConfirmationJob
  if DEFERRED_ENQUEUE_SUPPORTED
    self.enqueue_after_transaction_commit = BOOLEAN_ENQUEUE_POLICY ? true : :always
  end
end

class ImmediateConfirmationJob < OrderConfirmationJob
  if DEFERRED_ENQUEUE_SUPPORTED
    self.enqueue_after_transaction_commit = BOOLEAN_ENQUEUE_POLICY ? false : :never
  end
end
