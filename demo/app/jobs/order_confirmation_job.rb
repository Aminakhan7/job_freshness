# frozen_string_literal: true

class OrderConfirmationJob < ApplicationJob
  include JobFreshness::Guard

  watch_changes :status, record_arg: 0

  # With real Sidekiq the retry is delayed so the scenario can change the order first.
  retry_on DemoTransientError, attempts: 3, wait: ->(_executions) { ENV["JF_DEMO_REDIS_URL"].present? ? 5 : 0 }

  def perform(order, simulate_failure: false)
    raise DemoTransientError, "simulated transient failure" if simulate_failure && executions == 1

    # A real app would call OrderMailer.confirmation(order).deliver_now here.
    ExecutionLog.create!(job_class: self.class.name, job_id: job_id, order_id: order.id, executions: executions,
                         note: "confirmation would be sent (no real email in demo)")
  end
end
