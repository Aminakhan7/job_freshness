# frozen_string_literal: true

RSpec.describe "Snapshot and Serialization" do
  let(:key) { JobFreshness.configuration.keyring.current }
  let(:order) { create_order }
  let(:snapshot) { JobFreshness::Snapshot.capture(record: order, attributes: %w[status payment_status], key: key) }

  describe JobFreshness::Snapshot do
    it "captures fingerprints only, sealed, for persisted values" do
      expect(snapshot.gid).to eq(order.to_global_id.to_s)
      expect(snapshot.attributes).to eq(%w[status payment_status])
      expect(snapshot.fingerprints.values).to all(match(JobFreshness::Fingerprint::HEX_PATTERN))
      expect(snapshot.seal_valid?(key)).to be(true)
      expect(snapshot).to be_frozen
    end

    it "does not expose fingerprints or the seal through inspect" do
      expect(snapshot.inspect).not_to include(snapshot.fingerprints["status"])
      expect(snapshot.inspect).not_to include(snapshot.seal)
    end

    it "ignores unsaved in-memory changes" do
      persisted = snapshot.fingerprints["status"]
      order.status = "cancelled" # not saved
      again = JobFreshness::Snapshot.capture(record: order, attributes: %w[status], key: key)
      expect(again.fingerprints["status"]).to eq(persisted)
    end
  end

  describe JobFreshness::Serialization do
    let(:dumped) { described_class.dump(snapshot) }

    it "round-trips through JSON" do
      loaded = described_class.load(JSON.parse(JSON.generate(dumped)))
      expect(loaded.fingerprints).to eq(snapshot.fingerprints)
      expect(loaded.gid).to eq(snapshot.gid)
      expect(loaded.seal_valid?(key)).to be(true)
    end

    it "contains no raw values" do
      json = JSON.generate(described_class.dump(snapshot))
      expect(json).not_to include("confirmed")
      expect(json).not_to include("paid")
    end

    {
      "non-hash" => "garbage",
      "missing version" => { "gid" => "x" },
      "bad gid" => :bad_gid,
      "bad key id" => :bad_kid,
      "non-hex fingerprint" => :bad_fp,
      "empty fingerprints" => :empty_fp,
      "missing seal" => :no_seal
    }.each do |label, mutation|
      it "rejects #{label} as corrupted" do
        data = dumped.dup
        case mutation
        when :bad_gid then data["gid"] = "not a gid"
        when :bad_kid then data["kid"] = "zz"
        when :bad_fp then data["fp"] = { "status" => "not-hex" }
        when :empty_fp then data["fp"] = {}
        when :no_seal then data.delete("seal")
        else data = mutation
        end
        expect { described_class.load(data) }.to raise_error(described_class::InvalidMetadata) { |e|
          expect(e.reason).to eq(:corrupted)
        }
      end
    end

    it "rejects unsupported versions distinctly" do
      expect { described_class.load(dumped.merge("v" => 2)) }
        .to raise_error(described_class::InvalidMetadata) { |e| expect(e.reason).to eq(:unsupported_version) }
    end

    it "rejects unavailable markers distinctly" do
      expect { described_class.load(described_class.dump_unavailable("SomeError")) }
        .to raise_error(described_class::InvalidMetadata) { |e| expect(e.reason).to eq(:snapshot_unavailable) }
    end

    it "detects tampering through the seal" do
      tampered = described_class.load(dumped.merge("fp" => { "status" => "0" * 64, "payment_status" => "1" * 64 }))
      expect(tampered.seal_valid?(key)).to be(false)
    end
  end
end
