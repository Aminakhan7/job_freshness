# frozen_string_literal: true

# Jobs used by spec/regression/review_fixes_spec.rb

module Trace
  @events = []

  class << self
    attr_reader :events

    def <<(event)
      @events << event
      self
    end

    def clear = @events.clear
  end
end

# A business-side parent class with its own callbacks (like ApplicationJob).
class CallbackParentJob < ActiveJob::Base
  before_perform { Trace << :parent_before }
  around_perform do |_job, block|
    Trace << :parent_around_in
    block.call
    Trace << :parent_around_out
  end
  after_perform { Trace << :parent_after }
  rescue_from(JobFreshness::StaleJobError) { Trace << :rescued_stale }
end

class GuardedCallbackChildJob < CallbackParentJob
  include JobFreshness::Guard
  watch_changes :status
  before_perform { Trace << :child_before }
  after_perform { Trace << :child_after }

  def perform(_order) = Trace << :perform
end

# Same callbacks, no guard: reference for "normal ActiveJob ordering".
class UnguardedCallbackChildJob < CallbackParentJob
  before_perform { Trace << :child_before }
  after_perform { Trace << :child_after }

  def perform(_order) = Trace << :perform
end

# Guard included in the parent, callbacks added by the child.
class GuardedCallbackParentJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status
  before_perform { Trace << :parent_before }
end

class CallbackGrandchildJob < GuardedCallbackParentJob
  before_perform { Trace << :child_before }
  after_perform { Trace << :child_after }

  def perform(_order) = Trace << :perform
end

# Watch list is redefined inside tests to simulate a deploy between enqueue and perform.
class DriftJob < ActiveJob::Base
  include JobFreshness::Guard
  watch_changes :status

  def perform(order) = Performed.record(self, order.id)
end
