# frozen_string_literal: true

RSpec.describe JobFreshness::Fingerprint do
  let(:gid) { "gid://app/Order/1" }

  def canon(value) = described_class.canonicalize(value)

  describe ".canonicalize" do
    it "is deterministic" do
      value = { "b" => [1, "x", nil], "a" => { "nested" => true } }
      expect(canon(value)).to eq(canon(value.dup))
    end

    it "distinguishes values that naive string conversion would collide", :aggregate_failures do
      distinct = [nil, "", "nil", 0, "0", 1, "1", 1.0, BigDecimal("1"), true, "true", false, :status, "status",
                  [], {}, [nil], ["a", "b"], ["ab"], ["a,b"], "a".b, Date.new(2026, 1, 1), "2026-01-01",
                  Time.utc(2026, 1, 1), -0.0, 0.0]
      encodings = distinct.map { |v| canon(v) }
      expect(encodings.uniq.size).to eq(distinct.size)
    end

    it "is independent of hash key order" do
      expect(canon({ "a" => 1, "b" => 2 })).to eq(canon({ "b" => 2, "a" => 1 }))
    end

    it "treats numerically equal decimals as equal" do
      expect(canon(BigDecimal("1.50"))).to eq(canon(BigDecimal("1.5")))
    end

    it "normalizes times to UTC with microsecond precision" do
      utc = Time.utc(2026, 5, 1, 12, 0, 0, 123_456)
      zoned = utc.in_time_zone("Asia/Karachi")
      expect(canon(zoned)).to eq(canon(utc))
      expect(canon(utc.to_datetime)).to eq(canon(utc))
      expect(canon(utc + Rational(1, 1_000_000))).not_to eq(canon(utc))
    end

    it "does not mutate Time values" do
      local = Time.new(2026, 5, 1, 12, 0, 0, "+05:00")
      canon(local)
      expect(local.utc_offset).to eq(5 * 3600)
    end

    it "handles non-UTF-8 strings and rejects unconvertible ones" do
      latin = "caf\xE9".dup.force_encoding(Encoding::ISO_8859_1)
      expect(canon(latin)).to eq(canon("café"))
      invalid = "\xFF".dup.force_encoding(Encoding::EUC_JP)
      expect { canon(invalid) }.to raise_error(JobFreshness::UnsupportedValueError, /UTF-8/)
    end

    it "rejects unsupported types without including the value" do
      secret_obj = Struct.new(:ssn).new("123-45-6789")
      expect { canon(secret_obj) }.to raise_error(JobFreshness::UnsupportedValueError) { |e|
        expect(e.message).not_to include("123-45-6789")
      }
    end
  end

  describe ".digest" do
    it "depends on the secret, record, attribute and value", :aggregate_failures do
      base = described_class.digest(TEST_SECRET, gid, "status", "confirmed")
      expect(base).to match(described_class::HEX_PATTERN)
      expect(described_class.digest(TEST_SECRET, gid, "status", "confirmed")).to eq(base)
      expect(described_class.digest(OTHER_SECRET, gid, "status", "confirmed")).not_to eq(base)
      expect(described_class.digest(TEST_SECRET, "gid://app/Order/2", "status", "confirmed")).not_to eq(base)
      expect(described_class.digest(TEST_SECRET, gid, "payment_status", "confirmed")).not_to eq(base)
      expect(described_class.digest(TEST_SECRET, gid, "status", "cancelled")).not_to eq(base)
    end

    it "never contains the raw value" do
      expect(described_class.digest(TEST_SECRET, gid, "email", "buyer@example.test")).not_to include("buyer")
    end
  end

  describe ".key_id" do
    it "is a stable 16-hex identifier that does not reveal the secret" do
      id = described_class.key_id(TEST_SECRET)
      expect(id).to match(described_class::KEY_ID_PATTERN)
      expect(described_class.key_id(TEST_SECRET)).to eq(id)
      expect(TEST_SECRET).not_to include(id)
    end
  end

  describe described_class::Keyring do
    it "puts the current key first and finds previous keys by id" do
      ring = described_class.new(TEST_SECRET, [OTHER_SECRET])
      expect(ring.current.secret).to eq(TEST_SECRET)
      expect(ring.find(JobFreshness::Fingerprint.key_id(OTHER_SECRET)).secret).to eq(OTHER_SECRET)
      expect(ring.find("0" * 16)).to be_nil
    end

    it "rejects invalid secrets" do
      expect { described_class.new(nil) }.to raise_error(JobFreshness::ConfigurationError)
      expect { described_class.new(TEST_SECRET, ["short"]) }.to raise_error(JobFreshness::ConfigurationError)
    end
  end
end
