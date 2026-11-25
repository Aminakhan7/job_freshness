# frozen_string_literal: true

module JobFreshness
  # Immutable enqueue-time state of the watched attributes: fingerprints only, never values.
  class Snapshot
    attr_reader :gid, :key_id, :fingerprints, :captured_at, :seal

    def self.capture(record:, attributes:, key:)
      gid = RecordResolver.global_id(record)
      values = RecordResolver.persisted_values(record, attributes)
      fingerprints = attributes.to_h { |attr| [attr, Fingerprint.digest(key.secret, gid, attr, values.fetch(attr))] }
      snapshot = new(gid: gid, key_id: key.id, fingerprints: fingerprints,
                     captured_at: Time.now.utc.iso8601(6))
      snapshot.sealed_with(key)
    end

    # All fields are normalized to frozen UTF-8 strings so the seal is identical before
    # and after a JSON round-trip (Ruby may produce ASCII-8BIT/US-ASCII strings here).
    def initialize(gid:, key_id:, fingerprints:, captured_at:, seal: nil)
      @gid = utf8(gid)
      @key_id = utf8(key_id)
      @fingerprints = fingerprints.to_h { |k, v| [utf8(k), utf8(v)] }.freeze
      @captured_at = captured_at && utf8(captured_at)
      @seal = seal && utf8(seal)
      freeze
    end

    def attributes = fingerprints.keys

    # Never print fingerprints or the seal (e.g. in exception messages or consoles).
    def inspect = "#<JobFreshness::Snapshot gid=#{gid} key_id=#{key_id} attributes=#{attributes}>"
    alias_method :to_s, :inspect

    def sealed_with(key)
      self.class.new(gid: gid, key_id: key_id, fingerprints: fingerprints, captured_at: captured_at,
                     seal: compute_seal(key))
    end

    def seal_valid?(key)
      Fingerprint.match?(seal, compute_seal(key))
    end

    private

    def utf8(value) = String.new(value.to_s, encoding: Encoding::UTF_8).freeze

    def compute_seal(key)
      Fingerprint.seal(key.secret, [gid, key_id, fingerprints, captured_at])
    end
  end
end
