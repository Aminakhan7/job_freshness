# frozen_string_literal: true

# Regression tests for the code-review findings. Each was written to fail before its fix.
RSpec.describe "code review regressions" do
  let!(:order) { create_order }

  def sql_selects
    count = 0
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      count += 1 if payload[:sql].start_with?("SELECT") && !%w[SCHEMA].include?(payload[:name])
    end
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end

  def key_id(secret) = JobFreshness::Fingerprint.key_id(secret)

  describe "H1: snapshots reflect the persisted database state" do
    it "snapshots the database row, not a stale in-memory instance, at enqueue" do
      stale_instance = Order.find(order.id)
      Order.where(id: order.id).update_all(status: "cancelled") # changed by another process
      OrderConfirmationJob.perform_later(stale_instance)        # instance still says "confirmed"
      QUEUE.drain
      expect(last_decision[:status]).to eq(:fresh) # snapshot = DB "cancelled" = current
    end

    it "compares against the database at perform even if the deserialized instance is stale" do
      OrderConfirmationJob.perform_later(order)
      stale_copy = Order.find(order.id)
      Order.where(id: order.id).update_all(status: "cancelled")
      allow(GlobalID::Locator).to receive(:locate).and_return(stale_copy) # e.g. cache / identity map
      QUEUE.drain
      expect(last_decision).to include(status: :stale, changed_attributes: ["status"])
      expect(Performed.calls).to be_empty
    end

    it "rejects enqueue when the row no longer exists in the database" do
      instance = Order.find(order.id)
      Order.where(id: order.id).delete_all
      expect { OrderConfirmationJob.perform_later(instance) }
        .to raise_error(JobFreshness::InvalidRecordError, /no longer exists/)
    end

    it "treats a row deleted between deserialization and the check as record_missing" do
      OrderConfirmationJob.perform_later(order)
      loaded = Order.find(order.id)
      allow(GlobalID::Locator).to receive(:locate).and_return(loaded)
      Order.where(id: order.id).delete_all
      QUEUE.drain
      expect(last_decision).to include(status: :record_missing, action: :skip)
      expect(Performed.calls).to be_empty
    end

    it "costs exactly one extra SELECT at enqueue and one at perform" do
      guarded_enqueue = sql_selects { OrderConfirmationJob.perform_later(order) }
      unguarded_enqueue = sql_selects { UnguardedJob.perform_later(order) }
      expect(guarded_enqueue - unguarded_enqueue).to eq(1)

      QUEUE.clear
      OrderConfirmationJob.perform_later(order)
      guarded_perform = sql_selects { QUEUE.drain }
      UnguardedJob.perform_later(order)
      unguarded_perform = sql_selects { QUEUE.drain }
      expect(guarded_perform - unguarded_perform).to eq(1)
    end

    it "re-raises a database failure during the perform-time query in enforce mode (never stale)" do
      OrderConfirmationJob.perform_later(order)
      allow(JobFreshness::RecordResolver).to receive(:persisted_values)
        .and_raise(ActiveRecord::ConnectionNotEstablished, "db down")
      expect { QUEUE.drain }.to raise_error(ActiveRecord::ConnectionNotEstablished)
      expect(last_decision).to include(status: :error, action: :raise)
      expect(Performed.calls).to be_empty
    end

    it "performs and reports a perform-time query failure in monitor mode" do
      configure(mode: :monitor)
      OrderConfirmationJob.perform_later(order)
      allow(JobFreshness::RecordResolver).to receive(:persisted_values)
        .and_raise(ActiveRecord::ConnectionNotEstablished, "db down")
      QUEUE.drain
      expect(Performed.calls.size).to eq(1)
      expect(last_decision).to include(status: :error, action: :perform)
    end

    it "re-raises the ORIGINAL error class when the enqueue-time query fails in enforce mode" do
      allow(JobFreshness::RecordResolver).to receive(:persisted_values)
        .and_raise(ActiveRecord::ConnectionNotEstablished, "db down")
      expect { OrderConfirmationJob.perform_later(order) }.to raise_error(ActiveRecord::ConnectionNotEstablished)
      expect(QUEUE.size).to eq(0)
    end

    it "stores an unavailable marker when the enqueue-time query fails in monitor mode" do
      configure(mode: :monitor)
      allow(JobFreshness::RecordResolver).to receive(:persisted_values)
        .and_raise(ActiveRecord::ConnectionNotEstablished, "db down")
      OrderConfirmationJob.perform_later(order)
      expect(stored_metadata).to eq("v" => 1, "unavailable" => "ActiveRecord::ConnectionNotEstablished")
    end

    it "bypasses the query cache" do
      Order.cache do
        OrderConfirmationJob.perform_later(order)
        Order.find(order.id) # warms the cache with the same query GlobalID will run
        Order.where(id: order.id).find_each { |o| o.status } # more cache warming (same-SQL reads)
        # Simulate a change by another process: a raw write on a separate connection-level path
        # that does not clear this connection's query cache.
        connection = Order.connection
        sql = "UPDATE orders SET status = 'cancelled' WHERE id = #{order.id}"
        if connection.adapter_name == "PostgreSQL"
          connection.raw_connection.exec(sql)
        else
          connection.raw_connection.execute(sql)
        end
        expect(Order.find(order.id).status).to eq("confirmed") # proves the cache now serves stale data
        QUEUE.drain
      end
      expect(last_decision[:status]).to eq(:stale)
    end
  end

  describe "monitor mode in a caller-owned PostgreSQL transaction", if: Order.connection.adapter_name == "PostgreSQL" do
    before { configure(mode: :monitor) }

    def expect_transaction_to_commit
      marker = nil
      Order.transaction do
        marker = create_order
        connection = Order.connection
        # Keep the model's cached column definition so the freshness SELECT reaches PostgreSQL.
        Order.columns_hash.fetch("status")
        connection.execute("ALTER TABLE orders RENAME COLUMN status TO temporarily_unavailable")
        # Deserialization uses SELECT * and must not reuse a plan for the original columns.
        connection.unprepared_statement { yield }
        expect(connection.select_value("SELECT 1")).to eq(1)
        connection.execute("ALTER TABLE orders RENAME COLUMN temporarily_unavailable TO status")
      end
      expect(Order.exists?(marker.id)).to be(true)
    end

    it "reports an unavailable snapshot at immediate enqueue and preserves the transaction" do
      expect_transaction_to_commit do
        ImmediateConfirmationJob.perform_later(order)
        expect(stored_metadata).to eq("v" => 1, "unavailable" => "ActiveRecord::StatementInvalid")
        expect(EventLog.snapshots.last).to include(status: :unavailable, reason: "ActiveRecord::StatementInvalid")
      end
    end

    it "reports the failed execution check, runs the job and preserves the transaction" do
      OrderConfirmationJob.perform_later(order)

      expect_transaction_to_commit do
        QUEUE.drain
        expect(last_decision).to include(status: :error, action: :perform, reason: "ActiveRecord::StatementInvalid")
        expect(Performed.calls).to eq([["OrderConfirmationJob", 1, order.id]])
      end
    end
  end

  describe "H2: skipped jobs run no business perform callbacks" do
    before { Trace.clear }

    it "runs none of the inherited or own callbacks when stale" do
      GuardedCallbackChildJob.perform_later(order)
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Trace.events).to eq([])
      expect(last_decision).to include(status: :stale, action: :skip)
    end

    it "runs none of the callbacks when the guard is included in the parent" do
      CallbackGrandchildJob.perform_later(order)
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Trace.events).to eq([])
    end

    it "keeps normal ActiveJob callback ordering for fresh jobs" do
      UnguardedCallbackChildJob.perform_later(order)
      QUEUE.drain
      reference = Trace.events.dup
      Trace.clear
      GuardedCallbackChildJob.perform_later(order)
      QUEUE.drain
      expect(Trace.events).to eq(reference)
      expect(reference).to include(:parent_before, :parent_around_in, :child_before, :perform, :child_after,
                                   :parent_around_out, :parent_after)
    end

    it "lets the parent's rescue_from handle StaleJobError (on_stale = :raise)" do
      configure(on_stale: :raise)
      GuardedCallbackChildJob.perform_later(order)
      order.update!(status: "cancelled")
      expect { QUEUE.drain }.not_to raise_error
      expect(Trace.events).to eq([:rescued_stale])
    end
  end

  describe "M1: notification subscriber failures are isolated" do
    def with_failing_subscriber(pattern)
      sub = ActiveSupport::Notifications.subscribe(pattern) { raise "subscriber bug" }
      yield
    ensure
      ActiveSupport::Notifications.unsubscribe(sub)
    end

    it "does not break enqueue or replace the snapshot when a snapshot subscriber raises" do
      with_failing_subscriber(JobFreshness::Instrumentation::SNAPSHOT_EVENT) do
        expect { OrderConfirmationJob.perform_later(order) }.not_to raise_error
      end
      expect(stored_metadata).to include("fp")
    end

    it "does not change execution when a decision subscriber raises" do
      with_failing_subscriber(JobFreshness::Instrumentation::DECISION_EVENT) do
        OrderConfirmationJob.perform_later(order)
        OrderConfirmationJob.perform_later(order)
        QUEUE.perform_next
        order.update!(status: "cancelled")
        expect { QUEUE.perform_next }.not_to raise_error
      end
      expect(Performed.calls.size).to eq(1) # fresh ran, stale skipped
      expect(TestLog.output).to match(/ERROR.*notification subscriber failed.*RuntimeError/)
    end
  end

  describe "M3: Rails-style secret_key_base rotation" do
    let(:old_base) { "old-secret-key-base-" * 4 }
    let(:new_base) { "new-secret-key-base-" * 4 }

    it "derives a stable, strong secret from a secret_key_base" do
      derived = JobFreshness::Fingerprint.derive_secret(old_base)
      expect(derived).to eq(JobFreshness::Fingerprint.derive_secret(old_base))
      expect(derived.bytesize).to be >= 32
      expect(derived).not_to eq(JobFreshness::Fingerprint.derive_secret(new_base))
    end

    it "verifies jobs enqueued under a previous secret_key_base" do
      configure(secret: JobFreshness::Fingerprint.derive_secret(old_base))
      OrderConfirmationJob.perform_later(order)
      configure(secret: JobFreshness::Fingerprint.derive_secret(new_base), previous_secret_key_bases: [old_base])
      QUEUE.drain
      expect(last_decision[:status]).to eq(:fresh)
    end

    it "refuses (enforce) jobs from a rotated-out secret_key_base instead of running them" do
      configure(secret: JobFreshness::Fingerprint.derive_secret(old_base))
      OrderConfirmationJob.perform_later(order)
      configure(secret: JobFreshness::Fingerprint.derive_secret(new_base))
      expect { QUEUE.drain }.to raise_error(JobFreshness::ValidationError) { |e| expect(e.reason).to eq(:unknown_key) }
      expect(Performed.calls).to be_empty
    end
  end

  describe "L1: watch list changed between enqueue and perform" do
    after { DriftJob.watch_changes :status }

    it "refuses (enforce) when a newly watched attribute has no baseline" do
      DriftJob.perform_later(order)
      DriftJob.watch_changes :status, :payment_status # deploy adds an attribute
      expect { QUEUE.drain }.to raise_error(JobFreshness::ValidationError) { |e| expect(e.reason).to eq(:watch_list_changed) }
      expect(Performed.calls).to be_empty
    end

    it "performs and reports in monitor mode" do
      configure(mode: :monitor)
      DriftJob.perform_later(order)
      DriftJob.watch_changes :status, :payment_status
      QUEUE.drain
      expect(last_decision).to include(status: :invalid, reason: :watch_list_changed, action: :perform)
    end

    it "is stale when a still-watched attribute changed, even after drift" do
      DriftJob.perform_later(order)
      DriftJob.watch_changes :status, :payment_status
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(last_decision).to include(status: :stale, changed_attributes: ["status"])
    end

    it "only compares attributes that are still watched when some were removed" do
      DriftJob.watch_changes :status, :payment_status
      DriftJob.perform_later(order)
      DriftJob.watch_changes :status # deploy removes payment_status
      order.update!(payment_status: "refunded")
      QUEUE.drain
      expect(last_decision[:status]).to eq(:fresh)
      expect(Performed.calls.size).to eq(1)
    end
  end

  describe "L4: invalid configuration does not corrupt the current configuration" do
    it "applies configure blocks atomically" do
      expect do
        JobFreshness.configure do |c|
          c.mode = :monitor
          c.previous_secrets = ["short"]
        end
      end.to raise_error(JobFreshness::ConfigurationError)
      expect(JobFreshness.configuration.mode).to eq(:enforce)
      expect(JobFreshness.configuration.keyring.key_ids).to eq([key_id(TEST_SECRET)])
    end

    it "rejects an invalid secret without replacing the valid one" do
      expect { JobFreshness.configuration.secret = "short" }.to raise_error(JobFreshness::ConfigurationError)
      expect(JobFreshness.configuration.keyring.current.id).to eq(key_id(TEST_SECRET))
    end

    it "rejects invalid previous secrets without replacing the valid list" do
      configure(previous_secrets: [OTHER_SECRET])
      expect { JobFreshness.configuration.previous_secrets = [OTHER_SECRET, 42] }
        .to raise_error(JobFreshness::ConfigurationError)
      expect(JobFreshness.configuration.previous_secrets).to eq([OTHER_SECRET])
    end
  end

  describe "L5: reset keeps the framework-provided secret" do
    after { JobFreshness.default_secret_provider = nil }

    it "keeps the default secret provider across reset_configuration!" do
      JobFreshness.default_secret_provider = -> { OTHER_SECRET }
      JobFreshness.reset_configuration!
      expect(JobFreshness.configuration.keyring.current.id).to eq(key_id(OTHER_SECRET))
    end

    it "still lets an explicit secret win over the default provider" do
      JobFreshness.default_secret_provider = -> { OTHER_SECRET }
      JobFreshness.reset_configuration!
      JobFreshness.configuration.secret = TEST_SECRET
      expect(JobFreshness.configuration.keyring.current.id).to eq(key_id(TEST_SECRET))
    end
  end
end
