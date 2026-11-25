# frozen_string_literal: true

require "open3"
require "rbconfig"

RSpec.describe "JobFreshness::Railtie (separate Rails process)" do
  let(:result) do
    env = {
      "CHECK_SECRET_KEY_BASE" => "railtie-check-secret-key-base-" * 4,
      "CHECK_OLD_SECRET_KEY_BASE" => "railtie-check-OLD-secret-key-base-" * 4,
      "RAILS_ENV" => "test"
    }
    script = File.expand_path("boot_app.rb", __dir__)
    out, err, status = Open3.capture3(env, RbConfig.ruby, "-I", File.expand_path("../../lib", __dir__), script)
    raise "Rails boot failed (#{status.exitstatus}):\n#{err}" unless status.success?

    JSON.parse(out.lines.last, symbolize_names: true)
  end

  it "loads the Railtie and derives the secret from secret_key_base" do
    expect(result[:railtie_loaded]).to be(true)
    expect(result[:current_kid]).to eq(result[:expected_kid])
  end

  it "keeps the Rails-derived secret after reset_configuration! (L5)" do
    expect(result[:after_reset_kid]).to eq(result[:expected_kid])
  end

  it "accepts previous secret_key_bases for rotation without changing the current key (M3)" do
    expect(result[:previous_kid_found]).to be(true)
    expect(result[:current_kid_after_rotation_config]).to eq(result[:expected_kid])
  end

  it "lets an explicit config.secret override the Rails-derived secret" do
    expect(result[:explicit_wins]).to be(true)
  end
end
