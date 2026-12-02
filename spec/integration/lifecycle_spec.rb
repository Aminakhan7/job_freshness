# frozen_string_literal: true

# Every example goes through the real path: serialize -> JSON text -> ActiveJob::Base.execute.
RSpec.describe "ActiveJob lifecycle integration" do
  let!(:order) { create_order }

  describe "core freshness" do
    it "executes a fresh job (watched attributes unchanged)" do
      OrderConfirmationJob.perform_later(order)
      QUEUE.drain
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
      expect(last_decision).to include(status: :fresh, action: :perform, record: "Order##{order.id}")
    end

    it "skips a stale job in enforce mode (watched attribute changed)" do
      OrderConfirmationJob.perform_later(order)
      order.update!(status: "cancelled")
      expect(QUEUE.drain).to eq(1)
      expect(Performed.calls).to be_empty
      expect(last_decision).to include(status: :stale, action: :skip, changed_attributes: ["status"], mode: :enforce)
    end

    it "executes when only unwatched attributes changed" do
      OrderConfirmationJob.perform_later(order)
      order.update!(notes: "gift wrap please", customer_email: "new@example.test")
      QUEUE.drain
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
    end

    it "detects a change in any of multiple watched attributes" do
      OrderFulfillmentJob.perform_later(order)
      order.update!(payment_status: "refunded")
      QUEUE.drain
      expect(Performed.calls).to be_empty
      expect(last_decision[:changed_attributes]).to eq(["payment_status"])
    end

    it "reports every changed watched attribute" do
      OrderFulfillmentJob.perform_later(order)
      order.update!(status: "cancelled", payment_status: "refunded")
      QUEUE.drain
      expect(last_decision[:changed_attributes]).to contain_exactly("status", "payment_status")
    end

    it "treats a change to nil as stale" do
      OrderConfirmationJob.perform_later(order)
      order.update!(status: nil)
      QUEUE.drain
      expect(last_decision[:status]).to eq(:stale)
    end

    it "treats a change from nil as stale and unchanged nil as fresh" do
      order.update!(notes: nil)
      NilableJob.perform_later(order)
      NilableJob.perform_later(order)
      QUEUE.perform_next
      expect(last_decision[:status]).to eq(:fresh)
      order.update!(notes: "now set")
      QUEUE.perform_next
      expect(last_decision[:status]).to eq(:stale)
    end

    it "considers a change that was reverted as fresh (documented limitation)" do
      OrderConfirmationJob.perform_later(order)
      order.update!(status: "cancelled")
      order.update!(status: "confirmed")
      QUEUE.drain
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
    end

    it "handles typed attributes (decimal, boolean, date, datetime, json, enum)" do
      order.update!(total: BigDecimal("10.50"), priority: false, ship_on: Date.new(2026, 12, 1),
                    confirmed_at: Time.utc(2026, 11, 1, 9, 30, 15, 123_456), metadata: { "gift" => true, "n" => [1, 2] },
                    fulfillment: :packed)
      TypedJob.perform_later(order)
      TypedJob.perform_later(order)
      QUEUE.perform_next
      expect(last_decision[:status]).to eq(:fresh)
      order.update!(priority: true, fulfillment: :shipped)
      QUEUE.perform_next
      expect(last_decision[:changed_attributes]).to contain_exactly("priority", "fulfillment")
    end

    it "keeps independent snapshots for multiple jobs watching the same record" do
      OrderConfirmationJob.perform_later(order)
      OrderFulfillmentJob.perform_later(order)
      order.update!(payment_status: "refunded")
      QUEUE.drain
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
    end

    it "supports a non-zero record_arg position" do
      SecondArgumentJob.perform_later("label", order)
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(last_decision[:status]).to eq(:stale)
    end

    it "supports keyword arguments" do
      KeywordJob.perform_later(note: "hi", order: order)
      KeywordJob.perform_later(note: "hi", order: order)
      QUEUE.perform_next
      expect(Performed.calls.last).to eq(["KeywordJob", 1, "hi", order.id])
      order.update!(status: "cancelled")
      QUEUE.perform_next
      expect(last_decision[:status]).to eq(:stale)
    end
  end

  describe "modes and configuration" do
    it "monitor mode reports stale jobs but executes them" do
      configure(mode: :monitor)
      OrderConfirmationJob.perform_later(order)
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
      expect(last_decision).to include(status: :stale, action: :perform, mode: :monitor)
      expect(TestLog.output).to match(/WARN.*"status":"stale"/)
    end

    it "on_stale = :raise raises StaleJobError so applications can rescue_from/discard_on it" do
      configure(on_stale: :raise)
      OrderConfirmationJob.perform_later(order)
      order.update!(status: "cancelled")
      expect { QUEUE.drain }.to raise_error(JobFreshness::StaleJobError) { |e| expect(e.changed_attributes).to eq(["status"]) }
      expect(Performed.calls).to be_empty
    end

    it "disabled mode preserves normal ActiveJob behaviour" do
      configure(enabled: false)
      OrderConfirmationJob.perform_later(order)
      expect(stored_metadata).to be_nil
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
      expect(EventLog.events).to be_empty
    end

    it "disabling between enqueue and perform executes without checking" do
      OrderConfirmationJob.perform_later(order)
      configure(enabled: false)
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
      expect(EventLog.decisions).to be_empty
    end

    it "leaves jobs without the guard untouched" do
      UnguardedJob.perform_later(order)
      expect(QUEUE.payloads.first).not_to have_key("job_freshness")
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Performed.jobs).to eq(["UnguardedJob"])
    end

    it "leaves guarded jobs without watch_changes untouched" do
      GuardWithoutWatchJob.perform_later(order)
      expect(stored_metadata).to be_nil
      QUEUE.drain
      expect(Performed.jobs).to eq(["GuardWithoutWatchJob"])
      expect(EventLog.events).to be_empty
    end

    it "applies to subclasses of guarded jobs and honours subclass overrides" do
      InheritedJob.perform_later(order)
      OverridingChildJob.perform_later(order)
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Performed.jobs).to eq(["OverridingChildJob"]) # watches payment_status only
    end
  end

  describe "serialization and payload" do
    it "stores versioned, sealed fingerprints and no raw values in the payload" do
      order.update!(status: "SENSITIVE-STATUS-VALUE", customer_email: "patient@example.test")
      OrderConfirmationJob.perform_later(order)
      payload_json = QUEUE.entries.first.json
      meta = stored_metadata
      expect(meta.keys).to contain_exactly("v", "gid", "kid", "fp", "at", "seal")
      expect(meta["v"]).to eq(1)
      expect(payload_json).not_to include("SENSITIVE-STATUS-VALUE")
      expect(payload_json).not_to include("patient@example.test")
    end

    it "never logs raw values, fingerprints or secrets" do
      order.update!(status: "SENSITIVE-STATUS-VALUE")
      OrderConfirmationJob.perform_later(order)
      fingerprint = stored_metadata["fp"]["status"]
      order.update!(status: "OTHER-SENSITIVE")
      QUEUE.drain
      output = TestLog.output + EventLog.events.inspect
      expect(output).not_to include("SENSITIVE")
      expect(output).not_to include(fingerprint)
      expect(output).not_to include(TEST_SECRET)
      expect(output).to include("stale")
    end

    it "captures snapshots for perform_all_later (bulk enqueue bypasses enqueue callbacks, not serialize)" do
      ActiveJob.perform_all_later([OrderConfirmationJob.new(order), OrderFulfillmentJob.new(order)])
      expect(QUEUE.payloads.map { |p| p["job_freshness"] }).to all(include("fp"))
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Performed.calls).to be_empty
    end
  end

  describe "retries" do
    it "preserves the original snapshot across retries and skips when stale" do
      FlakyJob.perform_later(order)
      original = stored_metadata
      expect { QUEUE.perform_next }.not_to raise_error # retry_on re-enqueues
      expect(QUEUE.size).to eq(1)
      expect(stored_metadata).to eq(original)
      expect(QUEUE.payloads.first["executions"]).to eq(1)

      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Performed.calls).to be_empty
      expect(last_decision).to include(status: :stale, executions: 2)
    end

    it "executes the retry when the record is still fresh" do
      FlakyJob.perform_later(order)
      QUEUE.drain
      expect(Performed.calls).to eq([["FlakyJob", 2, order.id]])
    end

    it "does not regenerate a snapshot when retrying a legacy job" do
      configure(enabled: false)
      FlakyJob.perform_later(order)
      configure(enabled: true)
      QUEUE.perform_next
      expect(QUEUE.payloads.fetch(0)).not_to have_key("job_freshness")
    end

    { "null" => nil, "false" => false }.each do |label, value|
      it "preserves explicit #{label} metadata across a monitor-mode retry" do
        configure(mode: :monitor)
        FlakyJob.perform_later(order)
        QUEUE.mutate_next { |data| data["job_freshness"] = value }

        QUEUE.perform_next

        expect(last_decision).to include(status: :invalid, action: :perform, reason: :corrupted)
        expect(QUEUE.payloads.fetch(0)).to include("job_freshness" => value, "executions" => 1)
      end
    end
  end

  describe "scheduled jobs" do
    it "captures at scheduling time and validates at execution time" do
      OrderConfirmationJob.set(wait: 1.hour).perform_later(order)
      expect(QUEUE.entries.first.scheduled_at).to be > Time.now.to_f
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(last_decision[:status]).to eq(:stale)
    end
  end

  describe "deleted records" do
    it "skips (discards) in enforce mode when the watched record was deleted" do
      OrderConfirmationJob.perform_later(order)
      order.destroy!
      expect { QUEUE.drain }.not_to raise_error
      expect(Performed.calls).to be_empty
      expect(last_decision).to include(status: :record_missing, action: :skip, reason: :record_not_found)
    end

    it "keeps ActiveJob's default (DeserializationError) in monitor mode" do
      configure(mode: :monitor)
      OrderConfirmationJob.perform_later(order)
      order.destroy!
      expect { QUEUE.drain }.to raise_error(ActiveJob::DeserializationError)
      expect(last_decision).to include(status: :record_missing, action: :raise)
    end

    it "discards a missing record when the snapshot was signed with an accepted previous key" do
      OrderConfirmationJob.perform_later(order)
      configure(secret: OTHER_SECRET, previous_secrets: [TEST_SECRET])
      order.destroy!

      expect { QUEUE.drain }.not_to raise_error
      expect(last_decision).to include(status: :record_missing, action: :skip)
    end

    {
      "an invalid seal" => -> { QUEUE.mutate_next { |payload| payload.fetch("job_freshness")["seal"] = "0" * 64 } },
      "a retired signing key" => -> { configure(secret: OTHER_SECRET) },
      "an unavailable signing key" => -> { configure(secret: nil, secret_provider: -> { raise IOError, "key unavailable" }) }
    }.each do |label, invalidate|
      it "preserves the deserialization error for a missing record with #{label}" do
        OrderConfirmationJob.perform_later(order)
        instance_exec(&invalidate)
        order.destroy!

        expect { QUEUE.drain }.to raise_error(ActiveJob::DeserializationError) { |error|
          expect(error.cause).to be_a(ActiveRecord::RecordNotFound)
        }
        expect(EventLog.decisions).to be_empty
        expect(Performed.calls).to be_empty
      end
    end

    it "lets an application's own discard_on DeserializationError take precedence" do
      DiscardingJob.perform_later(order)
      order.destroy!
      expect { QUEUE.drain }.not_to raise_error
      expect(EventLog.decisions).to be_empty
    end

    it "re-raises for legacy jobs (no snapshot to identify the record)" do
      configure(enabled: false)
      OrderConfirmationJob.perform_later(order)
      configure(enabled: true)
      order.destroy!
      expect { QUEUE.drain }.to raise_error(ActiveJob::DeserializationError)
    end
  end

  describe "infrastructure failures" do
    it "never treats a database outage during GlobalID deserialization as stale" do
      OrderConfirmationJob.perform_later(order)
      allow(GlobalID::Locator).to receive(:locate).and_raise(ActiveRecord::ConnectionNotEstablished, "db down")
      expect { QUEUE.drain }.to raise_error(ActiveJob::DeserializationError) { |e|
        expect(e.cause).to be_a(ActiveRecord::ConnectionNotEstablished)
      }
      expect(last_decision).to include(status: :error, action: :raise, reason: "ActiveRecord::ConnectionNotEstablished")
      expect(EventLog.decisions.map { |d| d[:status] }).not_to include(:stale)
    end

    it "raises the original error in enforce mode when an unexpected failure happens during the check" do
      OrderConfirmationJob.perform_later(order)
      allow(JobFreshness::Comparator).to receive(:changed_attributes).and_raise(IOError, "boom")
      expect { QUEUE.drain }.to raise_error(IOError, "boom")
      expect(Performed.calls).to be_empty
      expect(last_decision).to include(status: :error, reason: "IOError")
    end

    it "performs and reports in monitor mode when the check itself fails unexpectedly" do
      configure(mode: :monitor)
      OrderConfirmationJob.perform_later(order)
      allow(JobFreshness::Comparator).to receive(:changed_attributes).and_raise(IOError, "boom")
      QUEUE.drain
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
      expect(last_decision).to include(status: :error, action: :perform)
    end

    it "does not interfere with unrelated job exceptions" do
      ExplodingJob.perform_later(order)
      expect { QUEUE.drain }.to raise_error(ArgumentError, "unrelated application failure")
      expect(last_decision[:status]).to eq(:fresh)
    end
  end

  describe "legacy, corrupted and unverifiable metadata" do
    it "runs legacy jobs (no metadata) by default" do
      OrderConfirmationJob.perform_later(order)
      QUEUE.mutate_next { |data| data.delete("job_freshness") } # enqueued before the gem existed
      order.update!(status: "cancelled")
      QUEUE.drain
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
      expect(last_decision).to include(status: :legacy, action: :perform)
    end

    it "can skip or reject legacy jobs in enforce mode" do
      configure(on_missing_snapshot: :skip)
      OrderConfirmationJob.perform_later(order)
      QUEUE.mutate_next { |data| data.delete("job_freshness") }
      QUEUE.drain
      expect(Performed.calls).to be_empty

      configure(on_missing_snapshot: :raise)
      OrderConfirmationJob.perform_later(order)
      QUEUE.mutate_next { |data| data.delete("job_freshness") }
      expect { QUEUE.drain }.to raise_error(JobFreshness::ValidationError) { |e| expect(e.reason).to eq(:missing_snapshot) }
    end

    {
      "explicit null metadata" => [->(d) { d["job_freshness"] = nil }, :corrupted],
      "explicit false metadata" => [->(d) { d["job_freshness"] = false }, :corrupted],
      "garbage metadata" => [->(d) { d["job_freshness"] = "garbage" }, :corrupted],
      "unsupported version" => [->(d) { d["job_freshness"]["v"] = 99 }, :unsupported_version],
      "tampered fingerprint" => [->(d) { d["job_freshness"]["fp"]["status"] = "0" * 64 }, :integrity_check_failed],
      "unknown key" => [->(d) { d["job_freshness"]["kid"] = "f" * 16 }, :unknown_key],
      "record mismatch" => [->(d) { d["job_freshness"]["gid"] = "gid://job-freshness-test/Order/999999" },
                            :integrity_check_failed]
    }.each do |label, (mutation, reason)|
      it "rejects #{label} in enforce mode without calling it stale" do
        OrderConfirmationJob.perform_later(order)
        QUEUE.mutate_next(&mutation)
        expect { QUEUE.drain }.to raise_error(JobFreshness::ValidationError) { |e| expect(e.reason).to eq(reason) }
        expect(Performed.calls).to be_empty
        expect(last_decision).to include(status: :invalid, reason: reason)
      end

      it "performs and reports #{label} in monitor mode" do
        configure(mode: :monitor)
        OrderConfirmationJob.perform_later(order)
        QUEUE.mutate_next(&mutation)
        QUEUE.drain
        expect(Performed.jobs).to eq(["OrderConfirmationJob"])
        expect(last_decision).to include(status: :invalid, action: :perform, reason: reason)
      end
    end

    it "detects a payload whose snapshot belongs to a different record" do
      other = create_order
      OrderConfirmationJob.perform_later(other)
      other_meta = stored_metadata
      QUEUE.clear
      OrderConfirmationJob.perform_later(order)
      QUEUE.mutate_next { |d| d["job_freshness"] = other_meta }
      expect { QUEUE.drain }.to raise_error(JobFreshness::ValidationError) { |e| expect(e.reason).to eq(:record_mismatch) }
    end
  end

  describe "secret rotation" do
    it "verifies snapshots made with a previous secret" do
      OrderConfirmationJob.perform_later(order)
      OrderConfirmationJob.perform_later(order)
      configure(secret: OTHER_SECRET, previous_secrets: [TEST_SECRET])
      QUEUE.perform_next
      expect(last_decision[:status]).to eq(:fresh)
      order.update!(status: "cancelled")
      QUEUE.perform_next
      expect(last_decision[:status]).to eq(:stale)
    end

    it "treats a snapshot from an unknown secret as invalid, never stale" do
      OrderConfirmationJob.perform_later(order)
      configure(secret: OTHER_SECRET)
      expect { QUEUE.drain }.to raise_error(JobFreshness::ValidationError) { |e| expect(e.reason).to eq(:unknown_key) }
    end

    it "captures new snapshots with the current secret" do
      configure(secret: OTHER_SECRET, previous_secrets: [TEST_SECRET])
      OrderConfirmationJob.perform_later(order)
      expect(stored_metadata["kid"]).to eq(JobFreshness::Fingerprint.key_id(OTHER_SECRET))
    end
  end

  describe "enqueue-time validation" do
    it "rejects unknown watched attributes in enforce mode" do
      expect { UnknownAttributeJob.perform_later(order) }.to raise_error(JobFreshness::UnknownAttributeError)
      expect(QUEUE.size).to eq(0)
    end

    it "rejects out-of-range record positions" do
      expect { OutOfRangeJob.perform_later(order) }.to raise_error(JobFreshness::InvalidRecordError, /out of range/)
    end

    it "rejects unsupported record types" do
      expect { OrderConfirmationJob.perform_later("not a record") }
        .to raise_error(JobFreshness::InvalidRecordError, /unsupported record type String/)
    end

    it "rejects destroyed records" do
      order.destroy!
      expect { OrderConfirmationJob.perform_later(order) }.to raise_error(JobFreshness::InvalidRecordError, /destroyed/)
    end

    it "leaves unsaved records to ActiveJob's own SerializationError" do
      expect { OrderConfirmationJob.perform_later(Order.new) }.to raise_error(ActiveJob::SerializationError)
    end

    it "rejects unsupported value types without leaking the value" do
      order.update!(wrapped: "SECRET-WRAPPED")
      expect { WrappedJob.perform_later(order) }.to raise_error(JobFreshness::UnsupportedValueError) { |e|
        expect(e.message).not_to include("SECRET-WRAPPED")
      }
    end

    it "in monitor mode enqueues an 'unavailable' marker that enforce mode later refuses to trust" do
      configure(mode: :monitor)
      order.update!(wrapped: "x")
      WrappedJob.perform_later(order)
      expect(stored_metadata).to eq("v" => 1, "unavailable" => "JobFreshness::UnsupportedValueError")
      expect(EventLog.snapshots.last).to include(status: :unavailable)
      expect(TestLog.output).to match(/ERROR.*"status":"unavailable"/)

      configure(mode: :enforce)
      expect { QUEUE.drain }.to raise_error(JobFreshness::ValidationError) { |e| expect(e.reason).to eq(:snapshot_unavailable) }
    end

    it "in monitor mode does not break enqueue when the secret is missing" do
      JobFreshness.reset_configuration!
      configure(logger: TestLog.logger)
      expect { OrderConfirmationJob.perform_later(order) }.not_to raise_error
      expect(stored_metadata["unavailable"]).to eq("JobFreshness::ConfigurationError")
    end
  end

  describe "transactional enqueue" do
    it "with immediate enqueue, a rolled-back state change makes the job stale" do
      order.update!(status: "pending")
      Order.transaction do
        order.update!(status: "confirmed")
        ImmediateConfirmationJob.perform_later(order)
        raise ActiveRecord::Rollback
      end
      expect(QUEUE.size).to eq(1) # already enqueued: classic dual-write problem
      QUEUE.drain
      expect(Performed.calls).to be_empty
      expect(last_decision[:status]).to eq(:stale)
    end

    it "with enqueue_after_transaction_commit, the snapshot is taken after commit", if: DEFERRED_ENQUEUE_SUPPORTED do
      Order.transaction do
        DeferredConfirmationJob.perform_later(order)
        expect(QUEUE.size).to eq(0)
        order.update!(status: "confirmed-late") # change after perform_later, before commit
      end
      expect(QUEUE.size).to eq(1)
      QUEUE.drain
      expect(Performed.jobs).to eq(["DeferredConfirmationJob"]) # snapshot reflects committed state
    end

    it "with enqueue_after_transaction_commit, a rollback enqueues nothing", if: DEFERRED_ENQUEUE_SUPPORTED do
      Order.transaction do
        DeferredConfirmationJob.perform_later(order)
        raise ActiveRecord::Rollback
      end
      expect(QUEUE.size).to eq(0)
    end
  end

  describe "direct perform_now" do
    it "runs without a snapshot and records :not_enqueued" do
      order.status = "unsaved-change"
      OrderConfirmationJob.perform_now(order)
      expect(Performed.jobs).to eq(["OrderConfirmationJob"])
      expect(last_decision).to include(status: :not_enqueued, action: :perform)
    end
  end
end
