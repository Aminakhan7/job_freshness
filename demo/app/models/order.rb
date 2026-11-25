# frozen_string_literal: true

# Synthetic demo data only.
class Order < ApplicationRecord
  STATUSES = %w[pending confirmed cancelled shipped].freeze
  PAYMENT_STATUSES = %w[unpaid paid refunded].freeze

  validates :status, inclusion: { in: STATUSES }
  validates :payment_status, inclusion: { in: PAYMENT_STATUSES }
end
