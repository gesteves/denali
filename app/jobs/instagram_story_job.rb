# Posts an entry's first photo to Instagram Stories, from the admin.
#
# ⚠️ Like the feed posts (see MetaShareJob), the steps are spread across attempts: one attempt
# creates the story's container, and later ones check on it and publish it once Meta has
# processed the image. The container is kept between attempts, keyed by the job's jid.
#
# It used to do all of it in one attempt, sleeping for up to five minutes on one of Sidekiq's
# threads while Meta worked, and a retry made a new container, so an attempt that failed after
# publishing posted the story twice.
class InstagramStoryJob < ApplicationJob
  # A story lasts a day, so one still failing after six hours is better dropped than posted late.
  sidekiq_options queue: 'high', retry_for: 6.hours.to_i

  # How long a story's progress is kept: longer than the job retries for.
  STATE_TTL = 1.day

  # How many times to start over with a new container after Meta fails or expires one.
  MAX_RESTARTS = 2

  # How long to wait before checking on the container again.
  PENDING_DELAY = 10

  def self.retry_delay(count, exception)
    case exception
    when MetaContainerPendingError
      PENDING_DELAY
    when MetaAuthError, MetaContainerFailedError
      :discard
    else
      super
    end
  end

  def perform(entry_id, crop = false)
    return if !Rails.env.production?
    return if ENV['INSTAGRAM_APP_ID'].blank? || ENV['INSTAGRAM_APP_SECRET'].blank?

    entry = Entry.find_by(id: entry_id)
    return if entry.nil? || !entry.is_photo?
    raise UnprocessedPhotoError unless entry.photos_have_dimensions?

    instagram_account = entry.user.instagram_account
    return if instagram_account.blank?

    @state = read_state
    return if @state['published']

    instagram = Instagram.new(
      app_id: ENV['INSTAGRAM_APP_ID'],
      app_secret: ENV['INSTAGRAM_APP_SECRET'],
      social_account: instagram_account
    )

    # Stories only support single photos, so use the first photo
    photo = entry.photos.first
    return if photo.blank?

    publish_when_ready(instagram, photo, crop)
  end

  private

  def publish_when_ready(instagram, photo, crop)
    if @state['container']
      status = instagram.container_status(@state['container'])
      case status['code']
      when 'FINISHED'
        instagram.publish_container(@state['container'])
        return save_state('published' => true)
      when 'PUBLISHED'
        # Published by an earlier attempt whose response never arrived.
        return save_state('published' => true)
      when 'IN_PROGRESS'
        raise MetaContainerPendingError, "Instagram is still processing story container #{@state['container']}"
      else
        start_over(status)
      end
    end

    story_url = photo.instagram_story_url(crop: crop)
    # Meta fetches the image itself, and gives up on a slow fetch; a cached copy is a fast one.
    photo.warm_cache(story_url)
    save_state('container' => instagram.create_story_container(photo_url: story_url))
    raise MetaContainerPendingError, "Instagram is processing the new story container"
  end

  # Drops a failed or expired container, so a new one is made.
  def start_over(status)
    restarts = @state['restarts'].to_i + 1
    if restarts > MAX_RESTARTS
      raise MetaContainerFailedError, "Instagram story container ended #{status['code']} after #{MAX_RESTARTS} fresh starts: #{status['error']}"
    end

    logger.warn "[Instagram] Story container ended #{status['code']} (#{status['error']}); starting over"
    @state = { 'restarts' => restarts }
    write_state
  end

  # Where this job's progress is kept. A job run outside Sidekiq has no jid, and keeps nothing.
  def state_key
    "instagram-story/#{jid}" if jid.present?
  end

  def read_state
    (state_key && JobState.read(state_key)) || {}
  end

  def save_state(changes)
    @state = @state.merge(changes)
    write_state
  end

  def write_state
    return unless state_key
    # Without its progress, the next attempt would make a new container again, every few seconds.
    return if JobState.write(state_key, @state, expires_in: STATE_TTL)

    raise "Couldn't keep Instagram story progress"
  end
end
