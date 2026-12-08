class FlickrJob < ApplicationJob
  sidekiq_options queue: 'high'

  def perform(photo_id)
    return unless Rails.env.production?
    return if ENV['FLICKR_CONSUMER_KEY'].blank? || ENV['FLICKR_CONSUMER_SECRET'].blank?

    photo = Photo.find(photo_id)
    # Unpublished or deleted since this was enqueued.
    return unless photo.entry&.is_published?
    raise UnprocessedPhotoError unless photo.has_dimensions?

    flickr_account = photo.entry.user.flickr_account
    return if flickr_account.blank?

    flickr = FlickRaw::Flickr.new(ENV['FLICKR_CONSUMER_KEY'], ENV['FLICKR_CONSUMER_SECRET'])
    flickr.access_token = flickr_account.access_token
    flickr.access_secret = flickr_account.access_token_secret

    entry = photo.entry
    title = entry.plain_title
    caption = photo.flickr_caption

    tags = photo.flickr_tags
    # A retry after the upload went through (enqueuing the group and album jobs failed, say) must
    # not upload the photo again, so the ID Flickr gave it is kept between attempts.
    uploaded_photo_id = uploaded_photo_id_from_earlier_attempt
    if uploaded_photo_id.blank?
      uploaded_photo_id = URI.open(photo.image.url) do |file|
        flickr.upload_photo file.path, title: title, description: caption, tags: tags
      end
      remember_uploaded_photo_id(uploaded_photo_id)
    end

    if uploaded_photo_id&.match?(/\d+/)
      entry.flickr_groups.each do |group_url|
        FlickrGroupJob.perform_async(uploaded_photo_id, group_url, entry.user_id)
      end
      entry.flickr_albums.each do |album_url|
        FlickrAlbumJob.perform_async(uploaded_photo_id, album_url, entry.user_id)
      end
    end
  end

  private

  # How long an upload is remembered: past Sidekiq's last retry, about three weeks in.
  UPLOAD_TTL = 30.days

  # Keyed by the job's jid, which Sidekiq's retries keep. A job run outside Sidekiq has none, and
  # remembers nothing.
  def upload_key
    "flickr-upload/#{jid}" if jid.present?
  end

  def uploaded_photo_id_from_earlier_attempt
    JobState.read(upload_key) if upload_key
  end

  def remember_uploaded_photo_id(uploaded_photo_id)
    JobState.write(upload_key, uploaded_photo_id, expires_in: UPLOAD_TTL) if upload_key && uploaded_photo_id.present?
  end
end
