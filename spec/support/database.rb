# frozen_string_literal: true

# SQLite in-memory by default; DATABASE_URL (e.g. postgres://...) for PostgreSQL runs.
# With REDIS_URL (real Sidekiq worker threads) a file database is used, because every
# thread's connection to ":memory:" would see a different, empty database.
database_config =
  if ENV["DATABASE_URL"]
    ENV["DATABASE_URL"]
  elsif ENV["REDIS_URL"]
    require "fileutils"
    path = File.expand_path("../../tmp/sidekiq_e2e.sqlite3", __dir__)
    FileUtils.mkdir_p(File.dirname(path))
    FileUtils.rm_f(Dir["#{path}*"])
    { adapter: "sqlite3", database: path, timeout: 5000, pool: 10 }
  else
    { adapter: "sqlite3", database: ":memory:" }
  end
ActiveRecord::Base.establish_connection(database_config)
ActiveRecord::Migration.verbose = false
ActiveRecord::Base.include(GlobalID::Identification) unless ActiveRecord::Base < GlobalID::Identification
GlobalID.app = "job-freshness-test"

ActiveRecord::Schema.define do
  create_table :orders, force: true do |t|
    t.string :status
    t.string :payment_status
    t.string :customer_email
    t.text :notes
    t.decimal :total, precision: 10, scale: 2
    t.boolean :priority
    t.date :ship_on
    t.datetime :confirmed_at
    t.json :metadata
    t.integer :fulfillment, default: 0
    t.string :wrapped
    t.timestamps
  end
end

# A value object our canonicalizer deliberately does not support.
class WrappedValue
  def initialize(raw) = @raw = raw
  def ==(other) = other.is_a?(WrappedValue) && other.raw == raw
  attr_reader :raw
end

class WrappedType < ActiveModel::Type::Value
  def cast(value) = value.nil? || value.is_a?(WrappedValue) ? value : WrappedValue.new(value.to_s)
  def serialize(value) = value&.raw
  def deserialize(value) = value && WrappedValue.new(value)
end

class Order < ActiveRecord::Base
  enum :fulfillment, { pending: 0, packed: 1, shipped: 2 }
  attribute :wrapped, WrappedType.new
end

module TestDatabase
  module_function

  def clean
    Order.delete_all
  end
end
