class Blog < ApplicationRecord
  include Rails.application.routes.url_helpers
  include Formattable
  include Transformable

  has_many :entries, dependent: :destroy
  has_many :webhooks, dependent: :destroy
  has_many :push_subscriptions, dependent: :destroy
  has_many :publish_schedules, -> { order 'hour ASC' }, dependent: :destroy
  has_many :tag_customizations, -> { order 'updated_at DESC' }, dependent: :destroy
  has_one_attached :favicon
  has_one_attached :touch_icon
  has_one_attached :logo
  has_one_attached :og_image
  has_one_attached :placeholder

  belongs_to :standard_site_social_account, class_name: 'SocialAccount', optional: true

  validates :name, :about, presence: true
  validates :bluesky_reply_audience, inclusion: { in: Bluesky::REPLY_AUDIENCES.keys }

  # Pointing the blog at a different Bluesky account makes what we know about the old repo wrong.
  #
  # ⚠️ The document records name the publication by an at:// URI that holds the DID, so they each
  # become invalid on their own when the account changes. The publication's own fingerprint does
  # not: left in place it would report "unchanged" forever and never sync to the new repo.
  #
  # ⚠️ This is before_update, not after_commit. `belongs_to :blog, touch: true` on Entry means a
  # blog row is updated whenever an entry is saved, and an after_commit there sees the dirty
  # tracking of whatever the in-memory blog was last really saved with — for a freshly built blog,
  # its create. Dirty tracking *before* a save is not confused by a touch.
  before_update :forget_standard_site_repo, if: :will_save_change_to_standard_site_social_account_id?

  # The Bluesky account whose repo holds this blog's standard.site records.
  #
  # ⚠️ One repo per blog, whoever wrote the entry. A standard.site document names its publication
  # by URI, so documents scattered across authors' repos would each point at a publication that
  # isn't in their own repo, and verification would fail for all of them.
  #
  # @return [SocialAccount, nil] the account, or nil when it can't be used.
  def standard_site_account
    account = standard_site_social_account
    return if account.nil? || account.provider != 'bluesky'
    return if account.handle.blank? || account.access_token.blank? || account.server_url.blank?

    account
  end

  # @return [Boolean] whether this blog publishes to standard.site.
  def standard_site_enabled?
    standard_site_account.present?
  end

  # @return [String, nil] the at:// URI of this blog's publication record.
  def standard_site_publication_uri
    StandardSite.publication_uri(standard_site_did)
  end

  def formatted_about
    markdown_to_html(self.about)
  end

  def plain_about
    markdown_to_plaintext(self.about)
  end

  def favicon_url(opts = {})
    opts.reverse_merge!(width: 16, format: 'png')
    transformed_image_url(self.favicon.key, opts)
  end

  def touch_icon_url(opts = {})
    opts.reverse_merge!(width: 32, format: 'png')
    transformed_image_url(self.touch_icon.key, opts)
  end

  def logo_url(opts = {})
    opts.reverse_merge!(height: 60, format: 'png')
    transformed_image_url(self.logo.key, opts)
  end

  def og_image_url(opts = {})
    opts.reverse_merge!(width: 1200, height: 630, format: 'jpeg')
    transformed_image_url(self.og_image.key, opts)
  end

  def placeholder_url(opts = {})
    transformed_image_url(self.placeholder.key, opts)
  end

  def placeholder_srcset(srcset:, opts: {})
    opts.reverse_merge!(format: 'jpeg')
    widths = srcset.reject { |width| width > self.placeholder.metadata[:width] }
    src_width = widths.first
    src = transformed_image_url(self.placeholder.key, opts.merge(width: src_width).compact)
    srcset = widths.map { |w| "#{transformed_image_url(self.placeholder.key, opts.merge(width: w).compact)} #{w}w" }.join(', ')
    return src, srcset
  end

  def placeholder_processed?
    placeholder&.attached? && placeholder&.analyzed? && placeholder&.identified?
  end

  def placeholder_aspect_ratio
    return 0 if !placeholder_processed?
    (placeholder.metadata[:height].to_f/placeholder.metadata[:width].to_f).floor(2)
  end

  def placeholder_height_from_aspect_ratio(aspect_ratio)
    return nil if placeholder.metadata[:width].blank?
    ar = aspect_ratio.split(':').map(&:to_f)
    ((placeholder.metadata[:width].to_f * ar.last)/ar.first).round
  end

  def has_search?
    Rails.env.development? || ENV['ELASTICSEARCH_URL'].present?
  end

  def past_publish_schedules_today
    current_time = Time.current.in_time_zone(self.time_zone)
    self.publish_schedules.where('hour <= ?', current_time.hour)
  end

  # Memoized: a queued entry's publish date needs it, and a page lists many.
  def past_publish_schedules_today_count
    @past_publish_schedules_today_count ||= past_publish_schedules_today.count
  end

  def pending_publish_schedules_today
    current_time = Time.current.in_time_zone(self.time_zone)
    self.publish_schedules.where('hour > ?', current_time.hour)
  end

  def publish_date_for_new_queued_post
    if self.publish_schedules_count == 0
      nil
    else
      days = (((self.entries.queued&.last&.position || 0) + self.past_publish_schedules_today_count)/(self.publish_schedules_count || 1)).floor
      Time.current + days.days
    end
  end

  def publish_queued_entry!
    self.entries.queued&.first&.publish if self.time_to_publish_queued_entry?
  end

  def time_to_publish_queued_entry?
    current_time = Time.current.in_time_zone(self.time_zone)
    # When the clocks go back, an hour comes around twice and the hourly cron fires in both. The
    # second time through, the schedule for that hour has already had its entry.
    return false if (current_time - 1.hour).hour == current_time.hour

    self.publish_schedules.where(hour: current_time.hour).exists?
  end

  # The Cache-Tag values whose cached responses this blog's settings appear in.
  # The name, tag line and posts-per-page render into list pages as well as the
  # site chrome, so both tags go.
  #
  # Purged from Admin::BlogsController rather than an after_commit callback:
  # entries belong_to :blog, touch: true, so a callback would have to tell a
  # settings change from a touch, and dirty tracking can't — a touched record
  # keeps the saved_changes of whatever its in-memory instance last really
  # saved. Settings only ever change in the admin, so purge there, where the
  # intent is unambiguous.
  def cache_tags
    [CacheTags::BLOG, CacheTags::ENTRIES]
  end

  # Records that the settings themselves changed, as opposed to updated_at,
  # which entries move constantly through belongs_to :blog, touch: true.
  #
  # Conditional GETs need a validator that changes when the chrome does: an
  # entry page's Last-Modified is its entry's, so purging the edge leaves every
  # browser holding a copy that still revalidates to a 304. Keying that
  # validator on updated_at instead would go too far the other way and expire
  # every page whenever a background photo job touches an entry. Bumped from
  # Admin::BlogsController for the same reason the purge lives there — that's
  # the only place a settings change is unambiguous.
  def settings_changed!
    touch(:settings_updated_at)
  end

  private

  # @return [void]
  def forget_standard_site_repo
    self.standard_site_did = nil
    self.standard_site_fingerprint = nil
  end
end
