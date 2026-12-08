# Where jobs keep what they must not lose between attempts: a Meta share's progress, the entries
# the random shares have picked.
#
# It used to live in Rails.cache, whose Redis evicts keys to stay within its memory. Losing one
# of these isn't a cache miss: a share that forgets its progress posts again, and a random share
# that forgets a reservation picks the same entry twice. In production they go to Sidekiq's
# Redis, which never evicts. Elsewhere (and when that Redis isn't configured) they stay in
# Rails.cache.
module JobState
  NAMESPACE = 'job-state'

  # @return [ActiveSupport::Cache::Store]
  def self.store
    url = Rails.configuration.x.job_state_redis_url
    return Rails.cache if url.blank?

    @store ||= ActiveSupport::Cache::RedisCacheStore.new(
      url: url,
      namespace: NAMESPACE,
      ssl_params: { verify_mode: OpenSSL::SSL::VERIFY_NONE },
      connect_timeout: 2,
      read_timeout: 2,
      write_timeout: 2,
      reconnect_attempts: 1,
      error_handler: ->(method:, returning:, exception:) {
        Rails.logger.warn("Job state error: #{exception.class}: #{exception.message}")
      }
    )
  end

  def self.read(key)
    store.read(key)
  end

  # @return [Boolean] whether the value was kept. False when the store is down.
  def self.write(key, value, expires_in:)
    store.write(key, value, expires_in: expires_in) ? true : false
  end

  def self.exist?(key)
    store.exist?(key)
  end
end
