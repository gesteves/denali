require "active_support/core_ext/integer/time"

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot for better performance and memory savings (ignored by Rake tasks).
  config.eager_load = true

  # Full error reports are disabled.
  config.consider_all_requests_local = false

  # Turn on fragment caching in view templates.
  config.action_controller.perform_caching = true

  # Disable serving static files from `public/`, relying on NGINX/Apache to do so instead.
  config.public_file_server.enabled = ENV["RAILS_SERVE_STATIC_FILES"].present?
  config.public_file_server.headers = { 'Cache-Control' => 'public, max-age=31536000, immutable' }

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  config.action_controller.asset_host = ENV['ASSET_HOST'] if ENV['ASSET_HOST'].present?

  # Assume all access to the app is happening through a SSL-terminating reverse proxy.
  config.assume_ssl = true

  # Force all access to the app over SSL, use Strict-Transport-Security, and use secure cookies.
  config.force_ssl = true

  # Skip http-to-https redirect for the default health check endpoint.
  # config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }

  # Log to STDOUT with the current request id as a default log tag.
  config.logger = ActiveSupport::TaggedLogging.logger(STDOUT)
  config.log_tags = [:request_id]

  # Change to "debug" to log everything (including potentially personally-identifiable information!)
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")
  config.lograge.enabled = ENV.fetch("LOGRAGE_ENABLED", "true") == "true"

  # Use Redis for caching in production (separate from Sidekiq Redis).
  if ENV["REDIS_CACHE_URL"].present?
    config.cache_store = :redis_cache_store, {
      url: ENV["REDIS_CACHE_URL"],
      connect_timeout: 1,
      read_timeout: 1,
      write_timeout: 1,
      reconnect_attempts: 1,
      error_handler: ->(method:, returning:, exception:) {
        Rails.logger.warn("Redis cache error: #{exception.class}: #{exception.message}")
      }
    }
  end

  # What jobs keep between attempts goes to Sidekiq's Redis, which doesn't evict. See JobState.
  config.x.job_state_redis_url = ENV["REDIS_URL"]

  # Only the admin, which Fly serves directly, opens Action Cable connections.
  config.action_cable.allowed_request_origins = ["https://#{ENV['DOMAIN_ADMIN']}"]

  # Prevent health checks from clogging up the logs.
  config.silence_healthcheck_path = "/healthcheck"

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Replace the default in-process memory cache store with a durable alternative.
  # config.cache_store = :mem_cache_store

  # Replace the default in-process and non-durable queuing backend for Active Job.
  config.active_job.queue_adapter = :sidekiq

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Only use :id for inspections in production.
  config.active_record.attributes_for_inspect = [ :id ]

  # Enable DNS rebinding protection and other `Host` header attacks.
  # config.hosts = [
  #   "example.com",     # Allow requests from example.com
  #   /.*\.example\.com/ # Allow requests from subdomains like `www.example.com`
  # ]
  #
  # Skip DNS rebinding protection for the default health check endpoint.
  # config.host_authorization = { exclude: ->(request) { request.path == "/up" } }

  config.time_zone = 'Eastern Time (US & Canada)'
  config.active_storage.service = :cloudflare
  config.action_controller.action_on_open_redirect = :log
  # Enables ActiveStorage's image analyzer (which records width/height into blob
  # metadata). The app delivers all variants via Cloudflare Image Transformations,
  # not ActiveStorage, so this only affects analysis, not image generation.
  # :disabled silently breaks analysis, leaving photos without dimensions.
  config.active_storage.variant_processor = :mini_magick
end
