# frozen_string_literal: true

class CreateDemoTables < ActiveRecord::Migration[8.1]
  def change
    create_table :orders do |t|
      t.string :status, null: false
      t.string :payment_status, null: false
      t.string :customer_email, null: false
      t.text :notes
      t.timestamps
    end

    create_table :execution_logs do |t|
      t.string :job_class, null: false
      t.string :job_id, null: false
      t.integer :order_id
      t.integer :executions
      t.string :note
      t.timestamps
    end

    create_table :freshness_events do |t|
      t.string :job_class
      t.string :job_id
      t.integer :executions
      t.string :status
      t.string :action
      t.string :mode
      t.string :reason
      t.string :changed_attrs # "changed_attributes" is reserved by Active Record
      t.string :record
      t.timestamps
    end
  end
end
