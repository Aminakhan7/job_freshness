# frozen_string_literal: true

class OrderFulfillmentJob < ApplicationJob
  include JobFreshness::Guard

  watch_changes :status, :payment_status, record_arg: 0

  def perform(order)
    ExecutionLog.create!(job_class: self.class.name, job_id: job_id, order_id: order.id, executions: executions,
                         note: "fulfillment would start (demo)")
  end
end
