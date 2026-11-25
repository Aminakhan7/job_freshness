# frozen_string_literal: true

# Real Redis is used ONLY when JF_DEMO_REDIS_URL is set explicitly, pointing at a
# dedicated, disposable Redis. Without it the scenario runner uses Sidekiq::Testing
# (in-memory) and never connects to any Redis instance.
if (url = ENV["JF_DEMO_REDIS_URL"]).present?
  Sidekiq.configure_client { |config| config.redis = { url: url } }
  Sidekiq.configure_server { |config| config.redis = { url: url } }
end
