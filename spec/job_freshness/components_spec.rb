# frozen_string_literal: true

RSpec.describe "core components" do
  let(:key) { JobFreshness.configuration.keyring.current }
  let(:order) { create_order }

  describe JobFreshness::RecordResolver do
    it "extracts positional and keyword records", :aggregate_failures do
      expect(described_class.extract([order], 0)).to eq(order)
      expect(described_class.extract(["x", order], 1)).to eq(order)
      expect(described_class.extract(["x", { order: order }], :order)).to eq(order)
    end

    it "reports invalid positions and missing keywords" do
      expect { described_class.extract([order], 2) }.to raise_error(JobFreshness::InvalidRecordError, /out of range/)
      expect { described_class.extract([order], :order) }.to raise_error(JobFreshness::InvalidRecordError, /keyword/)
    end

    it "rejects unsupported, unsaved and destroyed records", :aggregate_failures do
      expect { described_class.global_id("a string") }.to raise_error(JobFreshness::InvalidRecordError, /unsupported/)
      expect { described_class.global_id(Order.new) }.to raise_error(JobFreshness::InvalidRecordError, /persisted/)
      expect { described_class.global_id(order.tap(&:destroy)) }.to raise_error(JobFreshness::InvalidRecordError, /destroyed/)
    end

    it "reads watched columns from the database and rejects unknown attributes" do
      expect(described_class.persisted_values(order, %w[status payment_status]))
        .to eq("status" => "confirmed", "payment_status" => "paid")
      expect { described_class.persisted_values(order, %w[nope]) }.to raise_error(JobFreshness::UnknownAttributeError)
      partial = Order.select(:id).find(order.id) # attributes not loaded: still read from the DB
      expect(described_class.persisted_values(partial, %w[status])).to eq("status" => "confirmed")
    end

    it "type-casts database values like loaded attributes (enum, json, decimal, time)" do
      order.update!(fulfillment: :packed, metadata: { "a" => [1] }, total: BigDecimal("2.50"),
                    confirmed_at: Time.utc(2026, 1, 2, 3, 4, 5, 6))
      values = described_class.persisted_values(order, %w[fulfillment metadata total confirmed_at])
      reloaded = Order.find(order.id)
      expect(values).to eq(%w[fulfillment metadata total confirmed_at].to_h { |a| [a, reloaded.attribute_in_database(a)] })
    end

    it "rejects virtual attributes that are not database columns" do
      klass = Class.new(Order) { attribute :virtual_flag, :boolean }
      stub_const("VirtualOrder", klass)
      record = VirtualOrder.find(order.id)
      expect { described_class.persisted_values(record, %w[virtual_flag]) }
        .to raise_error(JobFreshness::UnknownAttributeError, /not a database column/)
    end

    it "classifies missing-record deserialization errors precisely" do
      gid = order.to_global_id.to_s
      missing = begin
        begin
          Order.find(order.id + 1000)
        rescue ActiveRecord::RecordNotFound
          raise ActiveJob::DeserializationError
        end
      rescue ActiveJob::DeserializationError => e
        e
      end
      expect(described_class.missing_record_error?(missing, gid)).to be(false) # different id

      deleted_id = order.id
      order.destroy
      own = begin
        begin
          Order.find(deleted_id)
        rescue ActiveRecord::RecordNotFound
          raise ActiveJob::DeserializationError
        end
      rescue ActiveJob::DeserializationError => e
        e
      end
      expect(described_class.missing_record_error?(own, gid)).to be(true)

      infra = begin
        begin
          raise ActiveRecord::ConnectionNotEstablished, "db down"
        rescue ActiveRecord::ConnectionNotEstablished
          raise ActiveJob::DeserializationError
        end
      rescue ActiveJob::DeserializationError => e
        e
      end
      expect(described_class.missing_record_error?(infra, gid)).to be(false)
    end
  end

  describe JobFreshness::Comparator do
    let(:snapshot) { JobFreshness::Snapshot.capture(record: order, attributes: %w[status payment_status], key: key) }

    it "returns no changes for identical values" do
      expect(described_class.changed_attributes(snapshot, { "status" => "confirmed", "payment_status" => "paid" }, key))
        .to eq([])
    end

    it "returns exactly the changed attribute names" do
      changed = described_class.changed_attributes(snapshot, { "status" => "cancelled", "payment_status" => nil }, key)
      expect(changed).to eq(%w[status payment_status])
    end

    it "treats a different key as a mismatch (callers must select the snapshot's key)" do
      other = JobFreshness::Fingerprint::Keyring.new(OTHER_SECRET).current
      expect(described_class.changed_attributes(snapshot, { "status" => "confirmed", "payment_status" => "paid" }, other))
        .to eq(%w[status payment_status])
    end
  end

  describe JobFreshness::Decision do
    def action(status, **settings)
      config = JobFreshness::Configuration.new
      settings.each { |k, v| config.public_send(:"#{k}=", v) }
      described_class.action_for(status, config)
    end

    it "maps statuses to actions in enforce mode", :aggregate_failures do
      expect(action(:fresh, mode: :enforce)).to eq(:perform)
      expect(action(:not_enqueued, mode: :enforce)).to eq(:perform)
      expect(action(:stale, mode: :enforce)).to eq(:skip)
      expect(action(:stale, mode: :enforce, on_stale: :raise)).to eq(:raise)
      expect(action(:record_missing, mode: :enforce)).to eq(:skip)
      expect(action(:legacy, mode: :enforce)).to eq(:perform)
      expect(action(:legacy, mode: :enforce, on_missing_snapshot: :skip)).to eq(:skip)
      expect(action(:invalid, mode: :enforce)).to eq(:raise)
      expect(action(:error, mode: :enforce)).to eq(:raise)
    end

    it "never blocks in monitor mode except where ActiveJob itself cannot run", :aggregate_failures do
      %i[fresh not_enqueued stale legacy invalid error].each do |status|
        expect(action(status, mode: :monitor)).to eq(:perform)
      end
      expect(action(:record_missing, mode: :monitor)).to eq(:raise)
    end

    it "rejects unknown statuses" do
      expect { action(:weird) }.to raise_error(ArgumentError)
    end

    it "builds distinct exceptions" do
      stale = described_class.build(:stale, changed_attributes: %w[status]).exception
      expect(stale).to be_a(JobFreshness::StaleJobError)
      expect(stale.changed_attributes).to eq(%w[status])
      invalid = described_class.build(:invalid, reason: :unknown_key).exception
      expect(invalid).to be_a(JobFreshness::ValidationError)
      expect(invalid.reason).to eq(:unknown_key)
      expect(described_class.build(:legacy).exception.reason).to eq(:missing_snapshot)
    end
  end

  describe JobFreshness::Instrumentation do
    it "labels records without exposing anything but model and id" do
      expect(described_class.record_label("gid://app/Order/7")).to eq("Order#7")
      expect(described_class.record_label(nil)).to be_nil
    end

    it "never lets a broken logger change behaviour" do
      broken = Object.new
      def broken.info(*) = raise("logger down")
      configure(logger: broken)
      expect { described_class.log(:info, { a: 1 }) }.not_to raise_error
    end

    it "logs routine events at the configured level and problems at warn/error" do
      configure(log_level: :debug)
      expect(described_class.decision_level(:fresh)).to eq(:debug)
      expect(described_class.decision_level(:stale)).to eq(:warn)
      expect(described_class.decision_level(:invalid)).to eq(:error)
    end
  end
end
