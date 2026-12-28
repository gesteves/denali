# Shares a random entry on each of the given networks, on the schedule in config/sidekiq.yml.
#
# Each network gets a job of its own (RandomNetworkShareJob) that picks the entry and enqueues the
# share; this one only decides whether to share at all, and when. That way a failure on one network
# can't be retried into a second share on the others.
class RandomShareJob < ApplicationJob
  # A retry would enqueue every network again, including the ones the failed run already had.
  # Missing one run out of several a day is the better failure, and Bugsnag still hears about it.
  sidekiq_options retry: false

  # @param tags [String, Array<String>] tags the entry must have.
  # @param platforms [Array<String>] the networks to share on (see Entry::SHARE_NETWORKS).
  # @param not_shared_in_months [Integer] how long since the entry was last shared on a network.
  # @param excluded_tags [String, Array<String>] tags the entry mustn't have.
  # @param share_immediately [Boolean] share now, rather than at a random moment in the next hour.
  def perform(tags, platforms, not_shared_in_months = 12, excluded_tags = [], share_immediately = false)
    return if !Rails.env.production?
    # RandomNetworkShareJob asks again when it runs, for a photo published during the delay.
    return if RandomNetworkShareJob.new_photo_out?

    networks, unknown = Array(platforms).partition { |network| Entry::SHARE_NETWORKS.include?(network) }
    if unknown.any?
      logger.warn "[Social] Not sharing on #{unknown.map(&:inspect).join(', ')}: the networks are #{Entry::SHARE_NETWORKS.join(', ')}."
    end
    return if networks.empty?

    jobs = networks.map { |network| [network, Array(tags), not_shared_in_months.to_i, Array(excluded_tags)] }
    # The delay is on picking the entry, not on sharing it, so what's picked is still right when it
    # goes out.
    options = share_immediately ? {} : { at: networks.map { rand(0..60).minutes.from_now.to_f } }
    # One push for all of them, so a failure or a shutdown can't leave only some enqueued.
    RandomNetworkShareJob.perform_bulk(jobs, **options)
  end
end
