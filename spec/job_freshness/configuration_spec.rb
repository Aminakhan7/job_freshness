# frozen_string_literal: true

RSpec.describe JobFreshness::Configuration do
  subject(:config) { described_class.new }

  it "has conservative defaults" do
    expect(config).to have_attributes(enabled: true, mode: :monitor, on_stale: :skip,
                                      on_missing_snapshot: :perform, log_level: :info)
  end

  it "accepts strings or symbols for enumerated settings" do
    config.mode = "enforce"
    config.on_stale = :raise
    config.on_missing_snapshot = "skip"
    config.log_level = "debug"
    expect(config).to have_attributes(mode: :enforce, on_stale: :raise, on_missing_snapshot: :skip, log_level: :debug)
    expect(config).to be_enforce
  end

  it "rejects invalid values", :aggregate_failures do
    expect { config.mode = :strict }.to raise_error(JobFreshness::ConfigurationError, /mode must be one of/)
    expect { config.on_stale = :perform }.to raise_error(JobFreshness::ConfigurationError)
    expect { config.on_missing_snapshot = :explode }.to raise_error(JobFreshness::ConfigurationError)
    expect { config.log_level = :verbose }.to raise_error(JobFreshness::ConfigurationError)
    expect { config.enabled = "yes" }.to raise_error(JobFreshness::ConfigurationError)
    expect { config.secret_provider = "not callable" }.to raise_error(JobFreshness::ConfigurationError)
  end

  it "requires a secret before a keyring can be built" do
    expect { config.keyring }.to raise_error(JobFreshness::ConfigurationError, /secret is not configured/)
  end

  it "rejects short secrets at assignment" do
    expect { config.secret = "too-short" }.to raise_error(JobFreshness::ConfigurationError, /at least 32 bytes/)
    expect { config.previous_secrets = ["too-short"] }.to raise_error(JobFreshness::ConfigurationError)
    expect { config.previous_secret_key_bases = ["too-short"] }.to raise_error(JobFreshness::ConfigurationError)
  end

  it "derives previous secrets from previous_secret_key_bases" do
    config.secret = TEST_SECRET
    config.previous_secret_key_bases = ["b" * 64]
    derived_id = JobFreshness::Fingerprint.key_id(JobFreshness::Fingerprint.derive_secret("b" * 64))
    expect(config.keyring.key_ids).to eq([JobFreshness::Fingerprint.key_id(TEST_SECRET), derived_id])
  end

  it "copies without sharing the memoized keyring" do
    config.secret = TEST_SECRET
    config.keyring
    copy = config.dup
    copy.secret = OTHER_SECRET
    expect(config.keyring.current.id).to eq(JobFreshness::Fingerprint.key_id(TEST_SECRET))
  end

  it "validates explicit secrets eagerly in JobFreshness.configure" do
    expect { JobFreshness.configure { |c| c.secret = "short" } }.to raise_error(JobFreshness::ConfigurationError)
  end

  it "resolves a lazy secret provider once" do
    calls = 0
    config.secret_provider = -> { calls += 1; TEST_SECRET }
    2.times { config.keyring }
    expect(calls).to eq(1)
  end

  it "prefers an explicit secret over the provider" do
    config.secret_provider = -> { OTHER_SECRET }
    config.secret = TEST_SECRET
    expect(config.keyring.current.id).to eq(JobFreshness::Fingerprint.key_id(TEST_SECRET))
  end

  it "rebuilds the keyring when secrets change" do
    config.secret = TEST_SECRET
    first = config.keyring.current.id
    config.secret = OTHER_SECRET
    config.previous_secrets = [TEST_SECRET]
    expect(config.keyring.current.id).not_to eq(first)
    expect(config.keyring.find(first)).not_to be_nil
  end

  it "never exposes secrets through inspect" do
    config.secret = TEST_SECRET
    expect(config.inspect).not_to include(TEST_SECRET)
    expect(config.keyring.inspect).not_to include(TEST_SECRET)
    expect(config.keyring.current.inspect).not_to include(TEST_SECRET)
  end
end
