# frozen_string_literal: true

require "bigdecimal"
require "date"

module JobFreshness
  # Keyed HMAC-SHA256 fingerprints over a deterministic, type-tagged,
  # length-prefixed canonical encoding of attribute values.
  #
  # Encoding of a scalar: <tag><bytesize>:<payload>. Containers are prefixed with
  # their element count. The encoding is prefix-free, so distinct typed values never
  # share a canonical form (e.g. 1 vs "1" vs 1.0 vs true).
  module Fingerprint
    DIGEST = "SHA256"
    FINGERPRINT_DOMAIN = "job_freshness/fingerprint/v1"
    SEAL_DOMAIN = "job_freshness/seal/v1"
    KEY_ID_LABEL = "job_freshness/key-id/v1"
    HEX_PATTERN = /\A\h{64}\z/
    KEY_ID_PATTERN = /\A\h{16}\z/
    MIN_SECRET_BYTES = 32
    DERIVATION_SALT = "job_freshness/fingerprint/v1"

    module_function

    # Fingerprint of one attribute value, bound to the record identity and attribute
    # name so equal values on different records/attributes produce unrelated digests.
    def digest(secret, gid, attribute, value)
      hmac(secret, encode("s", FINGERPRINT_DOMAIN) << encode("s", gid) << encode("s", attribute) << canonicalize(value))
    end

    # Integrity seal over the whole snapshot. Lets us tell tampered/corrupted metadata
    # apart from a genuine attribute change.
    def seal(secret, fields)
      hmac(secret, encode("s", SEAL_DOMAIN) << canonicalize(fields))
    end

    # Fingerprint secret derived from a Rails-style secret_key_base. Deterministic and
    # independent of the app's key_generator settings, so rotation is reproducible:
    # pass old bases to config.previous_secret_key_bases.
    def derive_secret(secret_key_base)
      unless secret_key_base.is_a?(String) && secret_key_base.bytesize >= MIN_SECRET_BYTES
        raise ConfigurationError, "secret_key_base must be a String of at least #{MIN_SECRET_BYTES} bytes"
      end

      ActiveSupport::KeyGenerator.new(secret_key_base, iterations: 1000, hash_digest_class: OpenSSL::Digest::SHA256)
                                 .generate_key(DERIVATION_SALT, 64)
    end

    def valid_secret?(secret) = secret.is_a?(String) && secret.bytesize >= MIN_SECRET_BYTES

    # Non-secret identifier of a secret, stored in metadata to support rotation.
    def key_id(secret)
      OpenSSL::HMAC.hexdigest(DIGEST, secret, KEY_ID_LABEL)[0, 16]
    end

    def match?(expected, actual)
      expected.is_a?(String) && actual.is_a?(String) &&
        ActiveSupport::SecurityUtils.secure_compare(expected, actual)
    end

    def canonicalize(value)
      case value
      when nil then +"n0:".b
      when true then +"t0:".b
      when false then +"f0:".b
      when Integer then encode("i", value.to_s)
      when Float then encode("F", value.to_s) # shortest round-trip repr; keeps -0.0, NaN, Infinity distinct
      when BigDecimal then encode("d", value.to_s) # normalized: 1.5 and 1.50 are equal
      when String then string_encoding(value)
      when Symbol then encode("y", value.name)
      when ActiveSupport::TimeWithZone, Time, DateTime then encode("T", time_string(value))
      when Date then encode("D", value.iso8601)
      when Array
        value.each_with_object(+"a#{value.size}:".b) { |item, out| out << canonicalize(item) }
      when Hash
        pairs = value.map { |k, v| [canonicalize(k), canonicalize(v)] }.sort_by(&:first)
        pairs.each_with_object(+"h#{value.size}:".b) { |(k, v), out| out << k << v }
      else
        raise UnsupportedValueError, "unsupported watched value type #{value.class.name}"
      end
    end

    def encode(tag, payload)
      payload = payload.b
      (+"#{tag}#{payload.bytesize}:").b << payload
    end

    def hmac(secret, message)
      OpenSSL::HMAC.hexdigest(DIGEST, secret, message)
    end

    def string_encoding(value)
      return encode("b", value) if value.encoding == Encoding::BINARY

      encode("s", value.encoding == Encoding::UTF_8 ? value : value.encode(Encoding::UTF_8))
    rescue EncodingError
      raise UnsupportedValueError, "watched string value cannot be converted to UTF-8"
    end

    # Microsecond precision, UTC. Matches Rails' default datetime precision (6).
    def time_string(value)
      value.to_time.getutc.strftime("%Y-%m-%dT%H:%M:%S.%6NZ")
    end

    private_class_method :encode, :hmac, :string_encoding, :time_string

    # Current secret plus previous secrets (for rotation). Never exposes secrets via #inspect.
    class Keyring
      Key = Struct.new(:id, :secret) do
        def inspect = "#<JobFreshness key id=#{id}>"
        alias_method :to_s, :inspect
      end

      def initialize(current, previous = [])
        secrets = [current, *previous].map { |s| validate(s) }
        @keys = secrets.map { |s| Key.new(Fingerprint.key_id(s), s).freeze }.uniq(&:id).freeze
      end

      def current = @keys.first

      def find(id) = @keys.find { |key| key.id == id }

      def key_ids = @keys.map(&:id)

      def inspect = "#<JobFreshness::Fingerprint::Keyring key_ids=#{key_ids}>"
      alias_method :to_s, :inspect

      private

      def validate(secret)
        unless Fingerprint.valid_secret?(secret)
          raise ConfigurationError, "JobFreshness secrets must be Strings of at least #{MIN_SECRET_BYTES} bytes"
        end

        secret.dup.freeze
      end
    end
  end
end
