# frozen_string_literal: true

module JobFreshness
  # Versioned, JSON-safe representation of a Snapshot inside the ActiveJob payload
  # (`job.serialize["job_freshness"]`).
  #
  #   { "v" => 1, "gid" => "gid://app/Order/1", "kid" => "<16 hex>",
  #     "fp" => { "status" => "<64 hex>" }, "at" => "<iso8601>", "seal" => "<64 hex>" }
  #
  # When capture failed in monitor mode: { "v" => 1, "unavailable" => "ErrorClassName" }
  module Serialization
    KEY = "job_freshness"
    VERSION = 1
    # Shape check only; integrity is guaranteed by the HMAC seal.
    GID_PATTERN = %r{\Agid://[^/]+/([^/]+)/([^/?]+)}

    # Raised by .load for metadata that exists but cannot be trusted or understood.
    class InvalidMetadata < Error
      attr_reader :reason

      def initialize(reason)
        @reason = reason
        super("invalid job_freshness metadata (#{reason})")
      end
    end

    module_function

    def dump(snapshot)
      {
        "v" => VERSION,
        "gid" => snapshot.gid,
        "kid" => snapshot.key_id,
        "fp" => snapshot.fingerprints.to_h,
        "at" => snapshot.captured_at,
        "seal" => snapshot.seal
      }
    end

    def dump_unavailable(error_class_name)
      { "v" => VERSION, "unavailable" => error_class_name.to_s }
    end

    def load(data)
      raise InvalidMetadata, :corrupted unless data.is_a?(Hash) && data.key?("v")
      raise InvalidMetadata, :unsupported_version unless data["v"] == VERSION
      raise InvalidMetadata, :snapshot_unavailable if data.key?("unavailable")
      raise InvalidMetadata, :corrupted unless well_formed?(data)

      Snapshot.new(gid: data["gid"], key_id: data["kid"], fingerprints: data["fp"],
                   captured_at: data["at"], seal: data["seal"])
    end

    def well_formed?(data)
      gid, kid, fps, at, seal = data.values_at("gid", "kid", "fp", "at", "seal")
      gid.is_a?(String) && gid.match?(GID_PATTERN) &&
        kid.is_a?(String) && kid.match?(Fingerprint::KEY_ID_PATTERN) &&
        seal.is_a?(String) && seal.match?(Fingerprint::HEX_PATTERN) &&
        (at.nil? || at.is_a?(String)) &&
        fps.is_a?(Hash) && !fps.empty? &&
        fps.all? { |k, v| k.is_a?(String) && !k.empty? && v.is_a?(String) && v.match?(Fingerprint::HEX_PATTERN) }
    end
  end
end
