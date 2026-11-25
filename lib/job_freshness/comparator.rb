# frozen_string_literal: true

module JobFreshness
  # Compares enqueue-time fingerprints with fingerprints of the current persisted values.
  module Comparator
    module_function

    # Returns the names of attributes whose fingerprint differs (empty when fresh).
    # Only attributes present in current_values are compared (see watch-list drift).
    def changed_attributes(snapshot, current_values, key)
      snapshot.fingerprints.slice(*current_values.keys).each_with_object([]) do |(attr, original), changed|
        current = Fingerprint.digest(key.secret, snapshot.gid, attr, current_values.fetch(attr))
        changed << attr unless Fingerprint.match?(original, current)
      end
    end
  end
end
