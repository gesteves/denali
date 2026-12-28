# Picks a random entry to share on one network and enqueues the share. RandomShareJob enqueues
# one of these for each network on its schedule, to run at a random moment in the next hour.
#
# Enqueuing the share is the last thing it does, so a retry can't share twice: anything that fails
# before it leaves nothing shared, and the entry it had picked is reserved and won't be picked
# again.
class RandomNetworkShareJob < ApplicationJob
  sidekiq_options queue: 'high', retry_for: 1.hour.to_i

  SHARE_JOBS = {
    'Bluesky' => BlueskyJob,
    'Mastodon' => MastodonJob,
    'Instagram' => InstagramJob,
    'Threads' => ThreadsJob
  }.freeze

  # How many random entries to try before giving up on this run.
  CANDIDATES = 5

  # How long a picked entry is kept out of later picks. Until its share job records the share,
  # the entry stays eligible, so without this the next run could pick it again while the first
  # share was still waiting or retrying. Longer than ShareJob retries for.
  RESERVATION = 7.hours

  # @return [Boolean] whether a photo was published in the last hour. Its own shares take
  #   precedence over a random one.
  def self.new_photo_out?
    Entry.published.where('published_at > ?', 1.hour.ago).exists?
  end

  # @param network [String] one of Entry::SHARE_NETWORKS.
  # @param tags [Array<String>] tags the entry must have.
  # @param not_shared_in_months [Integer] how long since the entry was last shared on the network.
  # @param excluded_tags [Array<String>] tags the entry mustn't have.
  # @param _share_immediately [Boolean] unused. Jobs enqueued before RandomShareJob took over the
  #   delay still pass it.
  def perform(network, tags, not_shared_in_months, excluded_tags, _share_immediately = nil)
    return if !Rails.env.production?
    return if self.class.new_photo_out?

    share_job = SHARE_JOBS.fetch(network)
    pool = Blog.first.entries.eligible_for_random_share(
      platform: network,
      tags: tags,
      excluded_tags: excluded_tags,
      not_shared_in: not_shared_in_months.months
    )
    candidates = pool.reorder(weighted_random_order(network)).limit(CANDIDATES).with_share_includes.to_a
    entry = candidates.find { |candidate| shareable?(candidate, network, share_job) }

    if entry.nil?
      logger.info "[Social] Nothing to share on #{network}#{describe(tags, excluded_tags)}: " \
                  "#{pool.count} eligible, and none of the #{candidates.size} tried could go out."
      return
    end

    logger.info "[Social] Sharing \"#{entry.title}\" (#{entry.permalink_url}) on #{network}, " \
                "of #{pool.count} eligible#{describe(tags, excluded_tags)}."
    reserve(network, entry)
    enqueue(share_job, network, entry)
  end

  private

  # Puts the entries in a random order where one's chance of coming first is proportional to
  # 1 / (shares + 1), so the less an entry has been shared the likelier it's picked.
  #
  # ⚠️ A preference, not a cutoff. Picking only from the least shared would replay any series of
  # new photos a year later: each one has fewer shares than the whole archive, so it would be the
  # only choice on the day it became eligible, in the order they were first posted.
  #
  # Done by the database: sampling in Ruby would load every eligible entry to keep a few.
  def weighted_random_order(network)
    shares = Entry.arel_table[:"#{network.downcase}_shares_count"]
    Arel::Nodes::Multiplication.new(Arel.sql('-LN(1 - RANDOM())'), shares + 1)
  end

  def shareable?(entry, network, share_job)
    return false if reserved?(network, entry)
    return false unless share_job.available_for?(entry.user)
    return true if entry.valid_caption_for?(network)

    # The stored flags said the caption fit, but a tag or a tag customization has changed since
    # they were set. Bringing them up to date takes the entry out of the pool until it's fixed.
    entry.update_caption_validity
    false
  end

  def reservation_key(network, entry)
    "random-share/#{network.downcase}/#{entry.id}"
  end

  def reserved?(network, entry)
    JobState.exist?(reservation_key(network, entry))
  end

  def reserve(network, entry)
    JobState.write(reservation_key(network, entry), true, expires_in: RESERVATION)
  end

  # Enqueues the share with the caption that was just checked, so what goes out is what fit.
  def enqueue(share_job, network, entry)
    caption = entry.caption_for(network)
    args = [entry.id, caption]
    # Bluesky needs its record key up front, so a retry replaces the post instead of adding
    # another.
    args += [nil, nil, Bluesky.new_tid] if network == 'Bluesky'

    share_job.perform_async(*args)
  end

  def describe(tags, excluded_tags)
    description = ''
    description += " tagged #{tags.join(', ')}" if tags.any?
    description += " excluding #{excluded_tags.join(', ')}" if excluded_tags.any?
    description
  end
end
