require 'elasticsearch/model'

class Entry < ApplicationRecord
  include Elasticsearch::Model
  include Rails.application.routes.url_helpers
  include Formattable

  has_many :photos, -> { order 'position ASC' }, dependent: :destroy
  belongs_to :blog, touch: true
  belongs_to :user

  STATUSES = %w[draft queued published].freeze

  # The networks entries are shared on, by the names RandomShareJob's schedule uses.
  SHARE_NETWORKS = %w[Bluesky Mastodon Instagram Threads].freeze

  # The longest caption each network accepts. Bluesky counts graphemes and leaves out link URLs,
  # so it has rules of its own (Bluesky.valid_post_length?). Instagram's hashtags go in a comment,
  # not the caption.
  CAPTION_LIMITS = { 'Mastodon' => 500, 'Instagram' => 2200, 'Threads' => 500 }.freeze

  # How long to give the photo jobs (EXIF, geocoding, tagging) to finish with a new upload before
  # anything that depends on what they fill in goes out. See share_delay.
  PHOTO_PROCESSING_TIME = 2.minutes

  validates :title, presence: true
  validates :status, inclusion: { in: STATUSES }

  before_save :set_published_date, if: :is_published?
  before_save :set_entry_slug
  before_save :set_preview_hash
  before_save :set_sensitive

  after_commit :enqueue_caption_validity_job, if: :changed_caption_fields?
  after_commit :purge_cache_later, on: [:update, :destroy]

  # standard.site mirrors this entry as a site.standard.document. The sync decides publish against
  # delete from the reloaded row, so one callback covers a publish, an unpublish, a change to the
  # search-engine setting in either direction, and an edit to what the record carries.
  #
  # ⚠️ Guarded on the fields the record actually holds. The photo jobs touch an entry row for
  # reasons a reader would never call an edit, and a callback with no guard would queue a job for
  # every one of them.
  after_commit :sync_standard_site_later, on: [:create, :update], if: -> { standard_site_fields_changed? && standard_site_record_affected? }
  after_commit :delete_standard_site_document, on: :destroy

  # The admin's entry cards subscribe to their entry and refresh as the photo jobs fill it in. Each
  # job's save touches the entry, which counts as an update; the refreshes are debounced.
  broadcasts_refreshes
  # The admin's list pages also subscribe to the blog's entries, which tell them when an entry
  # joins, leaves or moves within one, since they have no card for an entry that's new to them.
  after_commit :broadcast_list_refresh, if: :changed_lists?

  acts_as_taggable_on :tags, :equipment, :locations, :styles
  acts_as_list scope: :blog

  accepts_nested_attributes_for :photos, allow_destroy: true, reject_if: ->(attributes) { attributes['image'].blank? && attributes['id'].blank? }

  settings index: { number_of_shards: 1 } do
    settings do
      mappings dynamic: false do
        indexes :id, type: :integer
        indexes :blog_id, type: :integer
        indexes :status, type: :keyword
        indexes :photos_count, type: :integer
        indexes :published_at, type: :date
        indexes :created_at, type: :date

        indexes :plain_title, type: :text, analyzer: :search_analyzer
        indexes :plain_body, type: :text, analyzer: :search_analyzer
        indexes :es_alt_text, type: :text, analyzer: :search_analyzer
        indexes :es_tags, type: :text, analyzer: :search_analyzer
        indexes :es_tag_slugs, type: :text, analyzer: :standard
        indexes :es_territories, type: :text, analyzer: :search_analyzer
        indexes :es_parks, type: :text, analyzer: :search_analyzer
        indexes :es_location, type: :geo_point

        # Keyword fields for exact matching and aggregations
        indexes :tag_names, type: :keyword
        indexes :tag_slugs, type: :keyword
      end
    end

    settings analysis: {
      filter: {
        asciifolding_preserve: {
          type: :asciifolding,
          preserve_original: true
        },
        search_synonyms: {
          type: :synonym_graph,
          synonyms: SEARCH_CONFIG[:synonyms]
        }
      },
      analyzer: {
        search_analyzer: {
          type: :custom,
          tokenizer: :standard,
          filter: [:lowercase, :asciifolding_preserve, :search_synonyms]
        }
      }
    }
  end

  after_commit on: [:create] do
    ElasticsearchJob.perform_async(self.id, 'create')
  end

  after_commit on: [:update] do
    ElasticsearchJob.enqueue_update(self.id)
  end

  after_commit on: [:destroy] do
    ElasticsearchJob.perform_async(self.id, 'delete')
  end

  # ⚠️ Keep this the last after_commit in the class. Moving an entry in or out of the queue list
  # saves it again, and a save of this same object from inside its own after_commit marks the
  # commit as handled: every update or create callback after this one in the chain is skipped.
  # Before it was moved here, publishing a queued entry never queued its standard.site sync.
  # (That save also leaves saved_changes holding only the list position, so a later touch of this
  # object can't fire the status change a second time.)
  after_commit :handle_status_change, if: :saved_change_to_status?

  def as_indexed_json(opts = nil)
    self.as_json(only: [:photos_count,
                        :status,
                        :published_at,
                        :created_at,
                        :blog_id,
                        :id],
                 methods: [:plain_body,
                           :plain_title,
                           :es_territories,
                           :es_tags,
                           :es_tag_slugs,
                           :es_alt_text,
                           :es_parks,
                           :es_location,
                           :tag_names,
                           :tag_slugs])
  end

  scope :with_graphql_includes, -> {
    includes(:user, photos: [:image_attachment, :image_blob, :camera, :lens, :film, :park, :crops, :territories], taggings: :tag)
  }

  # What building an entry's share captions reads: its tags, which the hashtags and topics match
  # against the blog's tag customizations, and its photos' gear and places. Loaded up front, the
  # captions are built from memory; otherwise every tag check is a query of its own.
  scope :with_share_includes, -> {
    includes(:blog, :user, taggings: :tag, photos: [:camera, :lens, :film, :park, :territories])
  }

  def self.published(order = 'entries.published_at DESC')
    where(status: 'published').order(order)
  end

  def self.drafted(order = 'entries.updated_at DESC')
    where(status: 'draft').order(order)
  end

  def self.queued(order = 'entries.position ASC')
    where(status: 'queued').order(order)
  end

  def self.mapped
    joins(:photos).where(entries: { show_location: true }).where.not(photos: { latitude: nil }).where.not(photos: { longitude: nil })
  end

  def self.photo_entries
    where('photos_count > 0')
  end

  def self.indexable_in_search_engines
    where(status: 'published', hide_from_search_engines: false).order('published_at ASC')
  end

  # Scopes for shareable entries on social platforms
  def self.shareable_on_bluesky(not_shared_in: 1.year)
    where(post_to_bluesky: true)
      .where("last_shared_on_bluesky_at IS NULL OR last_shared_on_bluesky_at < ?", not_shared_in.ago)
  end

  def self.shareable_on_mastodon(not_shared_in: 1.year)
    where(post_to_mastodon: true)
      .where("last_shared_on_mastodon_at IS NULL OR last_shared_on_mastodon_at < ?", not_shared_in.ago)
  end

  def self.shareable_on_threads(not_shared_in: 1.year)
    where(post_to_threads: true)
      .where("last_shared_on_threads_at IS NULL OR last_shared_on_threads_at < ?", not_shared_in.ago)
  end

  def self.shareable_on_instagram(not_shared_in: 1.year)
    where(post_to_instagram: true)
      .where("last_shared_on_instagram_at IS NULL OR last_shared_on_instagram_at < ?", not_shared_in.ago)
  end

  def self.with_minimum_bluesky_shares
    where(bluesky_shares_count: minimum(:bluesky_shares_count))
  end

  def self.with_minimum_mastodon_shares
    where(mastodon_shares_count: minimum(:mastodon_shares_count))
  end

  def self.with_minimum_threads_shares
    where(threads_shares_count: minimum(:threads_shares_count))
  end

  def self.with_minimum_instagram_shares
    where(instagram_shares_count: minimum(:instagram_shares_count))
  end

  def self.by_bluesky_share_priority
    reorder(:bluesky_shares_count, Arel.sql("COALESCE(last_shared_on_bluesky_at, published_at) ASC"))
  end

  def self.by_mastodon_share_priority
    reorder(:mastodon_shares_count, Arel.sql("COALESCE(last_shared_on_mastodon_at, published_at) ASC"))
  end

  def self.by_threads_share_priority
    reorder(:threads_shares_count, Arel.sql("COALESCE(last_shared_on_threads_at, published_at) ASC"))
  end

  def self.by_instagram_share_priority
    reorder(:instagram_shares_count, Arel.sql("COALESCE(last_shared_on_instagram_at, published_at) ASC"))
  end

  # The entries a random share on the network can pick from: the least shared of those not shared
  # there recently.
  #
  # ⚠️ Only entries a share would actually post. One the share jobs refuse (no photos, a caption
  # over the network's limit) is never recorded as shared, so it would stay in the least-shared
  # tier while everything else moved past it, until it was all the tier held and every random
  # share picked something that never went out.
  def self.eligible_for_random_share(platform:, tags: [], excluded_tags: [], not_shared_in: 1.year)
    base_query = published.photo_entries
    base_query = base_query.tagged_with(tags) if tags.any?
    base_query = base_query.tagged_with(excluded_tags, exclude: true) if excluded_tags.any?

    case platform
    when 'Bluesky'
      base_query.where(valid_bluesky_caption: true).shareable_on_bluesky(not_shared_in: not_shared_in).with_minimum_bluesky_shares
    when 'Mastodon'
      base_query.where(valid_mastodon_caption: true).shareable_on_mastodon(not_shared_in: not_shared_in).with_minimum_mastodon_shares
    when 'Instagram'
      base_query.where(valid_instagram_caption: true).shareable_on_instagram(not_shared_in: not_shared_in).with_minimum_instagram_shares
    when 'Threads'
      base_query.where(valid_threads_caption: true).shareable_on_threads(not_shared_in: not_shared_in).with_minimum_threads_shares
    else
      none
    end
  end

  # Elasticsearch refuses requests past from + size = 10,000
  # (index.max_result_window), so later pages can't be fetched at all.
  MAX_SEARCH_RESULTS = 10_000

  # Every word of a query becomes a fuzzy match against six fields, so an endless
  # one is an easy way to tie up Elasticsearch.
  MAX_SEARCH_QUERY_LENGTH = 200

  def self.search_page_in_range?(page, per_page)
    page.to_i >= 1 && page.to_i * per_page <= MAX_SEARCH_RESULTS
  end

  def self.full_search(query, page = 1, per_page = 10)
    recency = SEARCH_CONFIG[:recency_boost]
    search = {
      query: {
        function_score: {
          query: {
            multi_match: {
              query: query,
              fields: ['plain_title^3', 'plain_body', 'es_tags^2', 'es_alt_text', 'es_territories', 'es_parks'],
              type: 'most_fields',
              operator: 'and',
              fuzziness: 'AUTO',
              prefix_length: 2
            }
          },
          functions: [
            {
              gauss: {
                created_at: {
                  origin: recency[:origin],
                  scale: recency[:scale],
                  decay: recency[:decay]
                }
              },
              weight: recency[:weight]
            }
          ],
          boost_mode: recency[:boost_mode]
        }
      },
      sort: [
        '_score',
        { created_at: 'desc' }
      ],
      size: per_page,
      from: (page.to_i - 1) * per_page
    }
    self.search(search)
  end

  def self.published_search(query, page = 1, per_page = 10)
    recency = SEARCH_CONFIG[:recency_boost]
    search = {
      query: {
        function_score: {
          query: {
            bool: {
              must: [
                { term: { status: 'published' } },
                { range: { photos_count: { gt: 0 } } },
                {
                  multi_match: {
                    query: query,
                    fields: ['plain_title^3', 'plain_body', 'es_tags^2', 'es_alt_text', 'es_territories', 'es_parks'],
                    type: 'most_fields',
                    operator: 'and',
                    fuzziness: 'AUTO',
                    prefix_length: 2
                  }
                }
              ]
            }
          },
          functions: [
            {
              gauss: {
                published_at: {
                  origin: recency[:origin],
                  scale: recency[:scale],
                  decay: recency[:decay]
                }
              },
              weight: recency[:weight]
            }
          ],
          boost_mode: recency[:boost_mode]
        }
      },
      aggs: {
        top_results: {
          sampler: { shard_size: 10 },
          aggs: {
            matching_tags: {
              terms: { field: 'tag_names', size: 20 }
            }
          }
        }
      },
      sort: [
        '_score',
        { published_at: 'desc' }
      ],
      size: per_page,
      from: (page.to_i - 1) * per_page
    }
    self.search(search)
  end

  # Search with tag suggestions - returns both entries and top tags from results
  def self.search_with_tag_suggestions(query, page = 1, per_page = 10)
    # Run ES search with aggregations
    es_results = published_search(query, page, per_page)

    # Get the most common tags from the top 10 search results via ES aggregations
    suggested_tags = []
    if es_results.response.aggregations&.top_results&.matching_tags&.buckets
      # ES returns buckets ordered by doc_count (most common first)
      es_tag_names = es_results.response.aggregations.top_results.matching_tags.buckets.map { |b| b['key'] }

      excluded_tag_ids = ActsAsTaggableOn::Tagging
        .where(context: ['equipment', 'styles'])
        .distinct.select(:tag_id)

      tags_by_name = ActsAsTaggableOn::Tag
        .joins(:taggings)
        .where(name: es_tag_names, taggings: { context: ['tags', 'locations'] })
        .where.not(id: excluded_tag_ids)
        .distinct
        .index_by(&:name)

      # Preserve ES frequency order, filter to valid tags, take top ones
      suggested_tags = es_tag_names.map { |name| tags_by_name[name] }.compact.take(10)
    end

    { entries: es_results, suggested_tags: suggested_tags }
  end

  def self.find_by_url(url:)
    valid_controllers = ['entries']
    valid_actions = ['show']
    url = Rails.application.routes.recognize_path(url)
    raise ActiveRecord::RecordNotFound unless valid_controllers.include?(url[:controller]) && valid_actions.include?(url[:action])

    if url[:id].present?
      Entry.published.find(url[:id])
    elsif url[:preview_hash].present?
      Entry.find_by!(preview_hash: url[:preview_hash])
    else
      raise ActiveRecord::RecordNotFound
    end
  # Only a URL that doesn't route is a missing entry. Anything else (a database
  # error, say) has to surface as an error rather than a 404 the CDN caches.
  rescue ActionController::RoutingError
    raise ActiveRecord::RecordNotFound
  end

  def is_photo?     = photos_count.to_i > 0
  def is_photoset?  = photos_count.to_i > 1
  def is_text?      = photos_count.to_i.zero?
  def is_single_photo? = photos_count.to_i == 1

  def is_queued?
    self.status == 'queued'
  end

  def is_draft?
    self.status == 'draft'
  end

  def is_published?
    self.status == 'published'
  end

  # Publishes the entry, once. The hourly PublishJob and the admin's button can reach the same
  # queued entry at the same moment; without the lock both saves changed the status, and each
  # one's commit sent every share, webhook and notification. Whoever gets the lock second finds
  # the entry already published and leaves it alone.
  #
  # @return [Boolean] whether the entry is published.
  def publish
    # A lock reloads the row, which an unsaved record can't do and unsaved changes wouldn't survive.
    return publish_now if new_record? || has_changes_to_save?

    with_lock { is_published? || publish_now }
  end

  def publish_now
    self.status = 'published'
    self.save
  end

  def queue
    unless status == 'published'
      self.status = 'queued'
      self.save
    end
  end

  def draft
    unless status == 'published'
      self.status = 'draft'
      self.save
    end
  end

  def add_to_list
    insert_at(Entry.queued.size)
  end

  def newer
    if self.is_published?
      Entry.published('published_at ASC').where('published_at > ?', self.published_at).where.not(id: self.id).limit(1)&.first
    else
      nil
    end
  end

  def older
    if self.is_published?
      Entry.published.where('published_at < ?', self.published_at).where.not(id: self.id).limit(1)&.first
    else
      Entry.published.first
    end
  end

  def publish_date_for_queued
    if self.blog.publish_schedules_count == 0
      nil
    else
      days = ((self.position - 1 + self.blog.past_publish_schedules_today_count)/(self.blog.publish_schedules_count || 1)).floor
      Time.current + days.days
    end
  end

  # Raised by `related` when asked to, in place of the nil it otherwise returns for a failed search.
  class RelatedEntriesUnavailable < StandardError; end

  # @param count [Integer]
  # @param raise_on_error [Boolean] raise RelatedEntriesUnavailable when the search fails, so a
  #   caller that caches the result can tell "couldn't ask" from "there are none".
  # @return [Array<Entry>, nil] nil when the search failed.
  def related(count: 12, raise_on_error: false)
    begin
      results = Entry.search(related_query(count))
      # Preserve Elasticsearch score order by fetching IDs first, then reordering
      hit_ids = results.response.hits.hits.map { |h| h._id.to_i }
      records_by_id = Entry.includes(:user, photos: [:image_attachment, :image_blob, :camera, :lens, :film, :territories, :crops], taggings: :tag).where(id: hit_ids).index_by(&:id)
      hit_ids.map { |id| records_by_id[id] }.compact
    rescue => e
      logger.error "Fetching related entries failed with the following error: #{e}"
      raise RelatedEntriesUnavailable, e.message if raise_on_error
      nil
    end
  end

  def formatted_body
    markdown_to_html(self.body)
  end

  def plain_body
    markdown_to_plaintext(self.body)
  end

  def plain_title
    markdown_to_plaintext(self.title)
  end

  def territories(photos_collection = nil)
    return unless self.show_location?
    return @territories if defined?(@territories) && photos_collection.nil?
    photos_to_check = photos_collection || self.photos
    result = photos_to_check.flat_map(&:territories).uniq
    @territories = result if photos_collection.nil?
    result
  end

  def territory_list(photos_collection = nil)
    return unless self.show_location?
    return @territory_list if defined?(@territory_list) && photos_collection.nil?
    territory_data = self.territories(photos_collection)
    return unless territory_data.present?
    names = territory_data.map(&:name)
    result = if names.size > 2
      last = names.pop
      "#{names.join(', ')}, and #{last}"
    else
      names.join(' and ')
    end
    @territory_list = result if photos_collection.nil?
    result
  end

  def meta_description(photo = nil)
    photo ||= self.photos.first
    photo&.alt_text.presence || self.plain_body
  end

  def permalink_path
    if self.is_published?
      entry_long_path(self.id, self.slug)
    else
      preview_entry_path(self.preview_hash, self.slug)
    end
  end

  def permalink_url(params = {})
    if self.is_published?
      entry_long_url(self.id, self.slug, params.compact)
    else
      preview_entry_url(self.preview_hash, self.slug, params.compact)
    end
  end

  def short_permalink_url(opts = {})
    host = ENV['DOMAIN_SHORT'] || Rails.application.routes.default_url_options[:host]
    entry_url(self.id.to_s(36), url_opts(host: host))
  end

  def enqueue_publish_jobs
    OpenGraphJob.perform_async(self.id)
    # No captions: the jobs build them when they run, after the tags and EXIF data
    # that are filled in once the entry is saved.
    delay = share_delay
    enqueue_share(MastodonJob, delay, self.id, nil) if self.post_to_mastodon
    # The record key is also the feed's sort key, so a delayed share takes the key of the moment
    # it will actually go out.
    enqueue_share(BlueskyJob, delay, self.id, nil, nil, nil, delay ? Bluesky.new_tid(at: delay.from_now) : Bluesky.new_tid) if self.post_to_bluesky
    enqueue_share(InstagramJob, delay, self.id, nil) if self.post_to_instagram
    enqueue_share(ThreadsJob, delay, self.id, nil) if self.post_to_threads
    Webhook.deliver_all(self)
    PushSubscription.deliver_all(self)
    self.send_photos_to_flickr(delay) if self.post_to_flickr
  end

  def send_photos_to_flickr(delay = nil)
    self.photos.each { |p| enqueue_share(FlickrJob, delay, p.id) }
  end

  # How long the shares of a newly published entry should wait, or nil to go out now.
  #
  # The share jobs only wait for the photos' dimensions. The camera, the place and the tags that
  # come from them are filled in by a chain of other jobs (EXIF, then geocoding, then the tags),
  # which nothing orders against the shares. An entry from the queue was uploaded long before it's
  # published, so they're done. One published straight from the form isn't, and its shares went
  # out without the camera line, the location or the hashtags its location tags bring. Those wait
  # a couple of minutes for the photo jobs.
  #
  # @return [ActiveSupport::Duration, nil]
  def share_delay
    PHOTO_PROCESSING_TIME if self.photos.any? { |photo| photo.created_at > PHOTO_PROCESSING_TIME.ago }
  end

  def enqueue_share(job, delay, *args)
    delay ? job.perform_in(delay, *args) : job.perform_async(*args)
  end

  def combined_tags
    taggings = association(:taggings).loaded? ? self.taggings : self.taggings.includes(:tag)
    taggings.map(&:tag).uniq.compact
  end

  # Returns tags for a specific context, using preloaded taggings when available
  def tags_for_context(context)
    if association(:taggings).loaded?
      self.taggings.select { |t| t.context == context }.map(&:tag).uniq.compact
    else
      send(context.to_sym)
    end
  end

  # The blog's tag customizations with something in the given field. They're all
  # loaded once per entry, tags included: building the captions asks for them
  # several times, and matches_tags? reads every one's tags.
  def tag_customizations_with_field(field)
    @tag_customizations ||= blog.tag_customizations.includes(:tags).to_a
    @tag_customizations.select { |tc| tc.public_send(field).present? }
  end

  def combined_tag_list
    self.combined_tags.map(&:name)
  end

  def es_tags
    self.combined_tags.map(&:name).join(' ')
  end

  def es_tag_slugs
    self.combined_tags.map { |t| t.slug.gsub(/-/, '') }.join(' ')
  end

  def tag_names
    combined_tags.map(&:name)
  end

  def tag_slugs
    combined_tags.map(&:slug)
  end

  def tag_slugs_for_context(context)
    tags_for_context(context).map { |t| t.slug.gsub(/-/, '') }.join(' ')
  end

  def es_alt_text
    self.photos.map(&:alt_text).reject(&:blank?).join(' ')
  end

  def es_territories
    return '' unless self.show_location?
    self.photos.includes(:territories).flat_map { |p| p.territories.map(&:name) }.uniq.join(' ')
  end

  def es_parks
    return '' unless self.show_location?
    parks = self.photos.includes(:park).map(&:park).compact.uniq
    return '' if parks.empty?

    # Collect park codes (e.g., "yose") and generated initials (e.g., "ynp" from "Yosemite National Park")
    codes_and_initials = parks.flat_map do |park|
      result = []
      result << park.code.downcase if park.code.present?
      # Generate initials from display_name (e.g., "Yosemite National Park" -> "ynp")
      if park.display_name.present?
        initials = park.display_name.split.map { |word| word[0] }.join.downcase
        result << initials if initials.length > 1
      end
      result
    end

    codes_and_initials.uniq.join(' ')
  end

  def es_location
    return nil unless show_location?
    photo = photos.find { |p| p.latitude.present? && p.longitude.present? }
    return nil unless photo
    { lat: photo.latitude, lon: photo.longitude }
  end

  def bluesky_hashtags(count = 5)
    rng = hashtag_random
    entry_tags = tags_for_context('tags')
    entry_locations = tags_for_context('locations')
    entry_equipment = tags_for_context('equipment')
    entry_styles = tags_for_context('styles')
    all_tags = combined_tags
    tags = []
    location_tags = []
    equipment_tags = []
    style_tags = []
    more_tags = []

    tag_customizations_with_field(:bluesky_hashtags).each do |tag_customization|
      hashtags = tag_customization.bluesky_hashtags_to_a
      if tag_customization.matches_tags? entry_tags
        tags << hashtags
      elsif tag_customization.matches_tags? entry_locations
        location_tags << hashtags
      elsif tag_customization.matches_tags? entry_equipment
        equipment_tags << hashtags
      elsif tag_customization.matches_tags? entry_styles
        style_tags << hashtags
      elsif tag_customization.matches_tags? all_tags
        more_tags << hashtags
      end
    end

    bluesky_tags = ['#Photography'] + more_tags.shuffle(random: rng) + tags.shuffle(random: rng) + location_tags.shuffle(random: rng) + equipment_tags.shuffle(random: rng) + style_tags.shuffle(random: rng)
    bluesky_tags.flatten.compact.uniq.take(count).shuffle(random: rng).join(' ')
  end

  def mastodon_hashtags(count = 5)
    rng = hashtag_random
    entry_tags = tags_for_context('tags')
    entry_locations = tags_for_context('locations')
    entry_equipment = tags_for_context('equipment')
    entry_styles = tags_for_context('styles')
    all_tags = combined_tags
    tags = []
    location_tags = []
    equipment_tags = []
    style_tags = []
    more_tags = []

    tag_customizations_with_field(:mastodon_hashtags).each do |tag_customization|
      hashtags = tag_customization.mastodon_hashtags_to_a
      if tag_customization.matches_tags? entry_tags
        tags << hashtags
      elsif tag_customization.matches_tags? entry_locations
        location_tags << hashtags
      elsif tag_customization.matches_tags? entry_equipment
        equipment_tags << hashtags
      elsif tag_customization.matches_tags? entry_styles
        style_tags << hashtags
      elsif tag_customization.matches_tags? all_tags
        more_tags << hashtags
      end
    end

    mastodon_tags = ['#Photography'] + more_tags.shuffle(random: rng) + tags.shuffle(random: rng) + location_tags.shuffle(random: rng) + equipment_tags.shuffle(random: rng) + style_tags.shuffle(random: rng)
    mastodon_tags.flatten.compact.uniq.take(count).shuffle(random: rng).join(' ')
  end

  def mastodon_caption
    meta = []

    if is_single_photo?
      photo = photos.first
      meta << "📷 #{photo.formatted_camera}" if photo.formatted_camera.present?
      meta << "🎞 #{photo.formatted_exif}" if photo.formatted_exif.present? && photo.film.blank?
      meta << "🎞 #{photo.film.display_name}" if photo.film.present?
    end

    meta << "🔗 #{self.permalink_url}"
    hashtags = mastodon_hashtags
    meta << "\n#{hashtags}" if hashtags.present?

    caption = [self.plain_title]
    caption << self.mastodon_text if self.mastodon_text.present?
    caption << meta.join("\n").strip
    caption.reject(&:blank?).join("\n\n")
  end

  def bluesky_caption
    meta = []

    if is_single_photo?
      photo = photos.first
      meta << "📷 #{photo.formatted_camera}" if photo.formatted_camera.present?
      meta << "🎞 #{photo.formatted_exif}" if photo.formatted_exif.present? && photo.film.blank?
      meta << "🎞 #{photo.film.display_name}" if photo.film.present?
    end

    hashtags = bluesky_hashtags
    meta << "🏷️ #{hashtags}" if hashtags.present?

    caption = []
    caption << "[#{bluesky_link_label}](#{self.permalink_url})"
    caption << self.bluesky_text if self.bluesky_text.present?
    caption << meta.join("\n").strip
    caption.reject(&:blank?).join("\n\n")
  end

  # The title, safe to use as the words of a Markdown link.
  #
  # MarkdownLinks can't cross a bracket and has no escape rule, on purpose, so a title holding one
  # would leave the raw "[...](...)" in the post with a bare link on the URL. Parentheses read
  # the same to someone reading the post and can't break the span.
  #
  # @return [String] the title with its square brackets turned into parentheses.
  def bluesky_link_label
    self.plain_title.to_s.tr('[]', '()')
  end

  def instagram_caption
    meta = []

    if is_single_photo?
      photo = photos.first
      meta << "📷 #{photo.formatted_camera}" if photo.formatted_camera.present?
      meta << "🎞 #{photo.formatted_exif}" if photo.formatted_exif.present? && photo.film.blank?
      meta << "🎞 #{photo.film.display_name}" if photo.film.present?

      location = []
      location << photo.formatted_location if photo.formatted_location.present?
      location << "#{photo.territory_list} land" if photo.territories.present?

      meta << "📍 #{location.join(' – ')}" if location.present? && self.show_location?
    end

    caption = [self.plain_title]
    caption << self.instagram_text if self.instagram_text.present?
    caption << meta.join("\n").strip
    caption.reject(&:blank?).join("\n\n")
  end

  def instagram_hashtags(count = 5)
    rng = hashtag_random
    entry_tags = tags_for_context('tags')
    entry_locations = tags_for_context('locations')
    entry_equipment = tags_for_context('equipment')
    entry_styles = tags_for_context('styles')
    all_tags = combined_tags
    tags = []
    location_tags = []
    equipment_tags = []
    style_tags = []
    more_tags = []

    tag_customizations_with_field(:instagram_hashtags).each do |tag_customization|
      hashtags = tag_customization.instagram_hashtags_to_a
      if tag_customization.matches_tags? entry_tags
        tags << hashtags
      elsif tag_customization.matches_tags? entry_locations
        location_tags << hashtags
      elsif tag_customization.matches_tags? entry_equipment
        equipment_tags << hashtags
      elsif tag_customization.matches_tags? entry_styles
        style_tags << hashtags
      elsif tag_customization.matches_tags? all_tags
        more_tags << hashtags
      end
    end

    instagram_tags = more_tags.shuffle(random: rng) + tags.shuffle(random: rng) + location_tags.shuffle(random: rng) + equipment_tags.shuffle(random: rng) + style_tags.shuffle(random: rng)
    instagram_tags.flatten.compact.uniq.take(count).shuffle(random: rng).join(' ')
  end

  def threads_caption
    meta = []

    if is_single_photo?
      photo = photos.first
      meta << "📷 #{photo.formatted_camera}" if photo.formatted_camera.present?
      meta << "🎞 #{photo.formatted_exif}" if photo.formatted_exif.present? && photo.film.blank?
      meta << "🎞 #{photo.film.display_name}" if photo.film.present?

      location = []
      location << photo.formatted_location if photo.formatted_location.present?
      location << "#{photo.territory_list} land" if photo.territories.present?

      meta << "📍 #{location.join(' – ')}" if location.present? && self.show_location?
    end

    meta << "🔗 #{self.permalink_url}"

    caption = [self.plain_title]
    caption << self.threads_text if self.threads_text.present?
    caption << meta.join("\n").strip
    caption.reject(&:blank?).join("\n\n")
  end

  def threads_topic
    entry_tags = tags_for_context('tags')
    entry_locations = tags_for_context('locations')
    entry_equipment = tags_for_context('equipment')
    entry_styles = tags_for_context('styles')
    all_tags = combined_tags
    topics = []
    location_topics = []
    equipment_topics = []
    style_topics = []
    more_topics = []

    tag_customizations_with_field(:threads_topics).each do |tag_customization|
      topics_array = tag_customization.threads_topics_to_a
      if tag_customization.matches_tags? entry_tags
        topics.concat(topics_array)
      elsif tag_customization.matches_tags? entry_locations
        location_topics.concat(topics_array)
      elsif tag_customization.matches_tags? entry_equipment
        equipment_topics.concat(topics_array)
      elsif tag_customization.matches_tags? entry_styles
        style_topics.concat(topics_array)
      elsif tag_customization.matches_tags? all_tags
        more_topics.concat(topics_array)
      end
    end

    all_topics = ['Photographers of Threads'] + more_topics + topics + location_topics + equipment_topics + style_topics
    all_topics.uniq.sample(random: hashtag_random).presence
  end

  def plain_caption
    text = []
    text << self.plain_title
    text << self.plain_body
    text << self.permalink_url
    text.reject(&:blank?).join("\n\n")
  end

  def flickr_groups(count = 60)
    entry_tags = self.combined_tags
    entry_groups = []
    return entry_groups unless self.post_to_flickr_groups
    tag_customizations_with_field(:flickr_groups).each do |tag_customization|
      flickr_groups = tag_customization.flickr_groups_to_a
      if tag_customization.matches_tags? entry_tags
        entry_groups << flickr_groups
      end
    end
    entry_groups.flatten.compact.uniq[0, count]
  end

  def flickr_albums
    entry_tags = self.combined_tags
    entry_albums = []
    tag_customizations_with_field(:flickr_albums).each do |tag_customization|
      flickr_albums = tag_customization.flickr_albums_to_a
      if tag_customization.matches_tags? entry_tags
        entry_albums << flickr_albums
      end
    end
    entry_albums.flatten.compact.uniq
  end

  # ⚠️ The standard.site sync is enqueued here rather than left to the after_commit at the top of
  # this class. That callback is guarded on STANDARD_SITE_FIELDS, which are columns on entries, and
  # tags live in taggings — so a tag change touches nothing it watches. The entry form looks like it
  # works only because it sets modified_at, and even there the callback fires on the update that
  # precedes this call, so the record would carry the tags as they were before it.
  # All three kinds at once, in one save: one transaction and one round of
  # commit callbacks (search index, cache purge) rather than three.
  #
  # ⚠️ Every rebuild here and in add_tags runs under a row lock, from the row as it is once the lock
  # is held. The photo jobs save photos at the same time and each rebuilds from its own copy of the
  # entry; every rebuild also edits the plain tags, and acts-as-taggable-on writes whole lists, so a
  # copy that read the tags before another job changed them would undo that change.
  def update_tags
    with_lock do
      assign_equipment_tags
      assign_location_tags
      assign_style_tags
      save!
    end
    self.sync_standard_site_later
  end

  def update_equipment_tags
    with_lock do
      assign_equipment_tags
      save!
    end
  end

  def update_location_tags
    with_lock do
      assign_location_tags
      save!
    end
  end

  def update_style_tags
    with_lock do
      assign_style_tags
      save!
    end
  end

  def assign_equipment_tags
    equipment_tags = []
    self.photos.each do |p|
      equipment_tags << [p.camera&.make, p.camera&.display_name, p.film&.display_name]
      equipment_tags << p.lens&.display_name unless p.camera&.is_phone?
    end
    equipment_tags = equipment_tags.flatten.uniq.reject(&:blank?)
    self.equipment_list = equipment_tags
    self.tag_list.remove(equipment_tags)
  end

  def assign_location_tags
    location_tags = []
    tags = []
    self.tag_list.remove(Park.designations.map(&:pluralize) + Park.names + self.location_list)
    if self.show_location?
      self.photos.each do |p|
        if p.park.present?
          location_tags += [p.park.display_name, p.country, p.administrative_area].uniq.reject(&:blank?)
          tags << p.park.designation.pluralize if p.park.designation.present?
        else
          location_tags += [p.location, p.country, p.locality, p.sublocality, p.neighborhood, p.administrative_area].uniq.reject(&:blank?)
        end
      end
    end
    location_tags = location_tags.uniq.reject(&:blank?)
    self.location_list = location_tags
    self.tag_list.add(tags.uniq)
  end

  def assign_style_tags
    style_tags = []
    self.photos.each do |p|
      style_tags << (p.color? ? 'Color' : 'Black and White') unless p.color?.nil?
      style_tags << 'Film' if p.film.present?
      style_tags << 'Mobile' if p.camera&.is_phone?
    end
    style_tags = style_tags.flatten.uniq.reject(&:blank?)
    self.style_list = style_tags
    self.tag_list.remove(['Color', 'Black and White', 'Film', 'Mobile'])
  end

  def add_tags(new_tags)
    with_lock do
      self.tag_list.add(new_tags, parse: true)
      self.tag_list.remove(self.equipment_list + self.location_list + ['Color', 'Black and White', 'Film', 'Mobile'])
      # Changing the tag list doesn't change any of the entry's own columns, so
      # without this the save leaves updated_at alone and every cache keyed on
      # the entry (and on the blog it touches) keeps showing the old tags.
      self.updated_at = Time.current
      self.save!
    end
    self.sync_standard_site_later
  end

  def handle_status_change
    case status
    when 'published'
      remove_from_list
      enqueue_publish_jobs
    when 'draft'
      remove_from_list
    when 'queued'
      add_to_list
    end

    # Not debounced: a status change happens once, and until the purge lands the
    # entry is either missing from the edge's copy of the lists or still in it,
    # so a debounce window would just delay the change becoming visible.
    # purge_cache_later still schedules a trailing purge, which picks up
    # whatever the publish jobs change.
    #
    # The shared tag is named here rather than taken from cache_tags: an entry
    # that just stopped being published no longer claims it, but the lists it
    # was in still need invalidating.
    CachePurgeJob.perform_async(CacheTags.entry(self.id), CacheTags::ENTRIES)
  end

  def photos_have_dimensions?
    photos.any? && photos.all? { |p| p.has_dimensions? }
  end

  # Fields the site.standard.document record carries, plus the two that decide whether it exists at
  # all. `hide_from_search_engines` is the reason this is here: a hidden entry says noindex on its
  # own page, so it must not have a machine-readable copy on the PDS either.
  STANDARD_SITE_FIELDS = %w[status hide_from_search_engines title body slug published_at
                            modified_at].freeze

  # @return [Boolean] whether this save touched anything standard.site publishes.
  def standard_site_fields_changed?
    saved_changes.keys.intersect?(STANDARD_SITE_FIELDS)
  end

  # @return [Boolean] whether this save could change a record on the PDS: the entry is published,
  # or just stopped being. A draft or queued entry never had one, and a sync for it would be a job
  # with nothing to do — one for every new entry and every edit to a draft.
  def standard_site_record_affected?
    self.is_published? || attribute_before_last_save('status') == 'published'
  end

  # @return [void]
  def sync_standard_site_later
    StandardSiteJob.perform_async('sync_document', self.id) if self.blog&.standard_site_enabled?
  end

  # @return [void]
  def delete_standard_site_document
    StandardSiteJob.perform_async('delete_document', self.id) if self.blog&.standard_site_enabled?
  end

  def enqueue_caption_validity_job
    CaptionValidityJob.enqueue(self.id)
  end

  # @param network [String] one of SHARE_NETWORKS.
  # @return [String] the caption a share on that network posts.
  def caption_for(network)
    case network
    when 'Bluesky' then bluesky_caption
    when 'Mastodon' then mastodon_caption
    when 'Instagram' then instagram_caption
    when 'Threads' then threads_caption
    else raise ArgumentError, "Unknown network: #{network.inspect}"
    end
  end

  # @param network [String] one of SHARE_NETWORKS.
  # @return [Boolean] whether the caption fits within what the network accepts.
  def valid_caption_for?(network)
    caption = caption_for(network)
    case network
    when 'Bluesky' then Bluesky.valid_post_length?(caption)
    when 'Mastodon' then Mastodon.status_length(caption) <= CAPTION_LIMITS.fetch(network)
    else caption.length <= CAPTION_LIMITS.fetch(network)
    end
  end

  # The stream the admin's list pages subscribe to, for entries joining, leaving or moving within
  # them.
  #
  # @return [Array]
  def self.list_stream_for(blog)
    [blog, :entries]
  end

  # Records whether each network's caption fits, which the admin flags and the random shares
  # filter on. Without callbacks: it's a cache of the captions, not an edit. It still moves
  # updated_at, on this entry and on the blog the admin's list pages are cached on, and refreshes
  # the admin's pages, so the flags show.
  #
  # @return [void]
  def update_caption_validity
    validity = SHARE_NETWORKS.to_h { |network| [:"valid_#{network.downcase}_caption", valid_caption_for?(network)] }
    changed = validity.any? { |column, value| self[column] != value }
    update_columns(validity.merge(updated_at: Time.current))
    refresh_admin_pages(lists: changed)
  end

  # Tells the admin's open pages about a change made without callbacks (a counter, a flag): the
  # blog their lists are cached on moves, and the entry's own cards refresh.
  #
  # @param lists [Boolean] also refresh the list pages, for a change that moves the entry in or
  #   out of one of them (the shareable lists filter on share counts and caption flags).
  # @return [void]
  def refresh_admin_pages(lists: true)
    blog.touch
    broadcast_refresh_later
    broadcast_list_refresh if lists
  end

  # The Cache-Tag values whose cached responses this entry appears in. Mirrors
  # what the controllers attach; see CacheTags.
  #
  # Reads current state rather than dirty tracking: photos touch their entry, and
  # a touched record keeps the saved_changes of whatever its in-memory instance
  # last really saved, so status_previously_changed? can't be trusted here. An
  # entry leaving the lists is handled explicitly in handle_status_change.
  def cache_tags
    tags = [CacheTags.entry(self.id)]
    # Lists, feeds and sitemaps only show published entries, so editing a draft
    # must not invalidate them — and every upload edits a draft repeatedly, as
    # the EXIF, alt text, color, geocoding and blurhash jobs each save a photo
    # and touch this entry.
    tags << CacheTags::ENTRIES if self.is_published?
    tags
  end

  def purge_cache_later
    CachePurgeJob.enqueue(*cache_tags)
  end

  private

  # @return [void]
  def broadcast_list_refresh
    broadcast_refresh_later_to(*Entry.list_stream_for(blog))
  end

  # A new or deleted entry, or one that changed list or place in one.
  #
  # @return [Boolean]
  def changed_lists?
    previously_new_record? || destroyed? || saved_change_to_status? || saved_change_to_position?
  end

  # Hashtags and topics are picked at random from the matching customizations,
  # but seeded by the entry, so every caption built for it picks the same ones.
  # Otherwise CaptionValidityJob would check the length of one draw and the
  # share job would post another, which could be over the limit.
  def hashtag_random
    Random.new(self.id.to_i)
  end

  def url_opts(opts)
    if Rails.env.production?
      opts.reverse_merge!(protocol: Rails.configuration.force_ssl ? 'https' : 'http')
    else
      opts.reverse_merge!(only_path: true)
    end
    opts
  end

  def set_published_date
    if self.is_published? && self.published_at.blank?
      time = Time.current
      self.published_at = time
      self.modified_at  = time
    end
  end

  def set_entry_slug
    if self.slug.blank?
      self.slug = self.title.parameterize
    else
      self.slug = self.slug.parameterize
    end
  end

  def set_sensitive
    if self.content_warning.present?
      self.is_sensitive = true
    end
  end

  def set_preview_hash
    if self.preview_hash.blank?
      self.preview_hash = SecureRandom.hex(16)
    end
  end

  def changed_caption_fields?
    saved_change_to_title? ||
    saved_change_to_mastodon_text? ||
    saved_change_to_bluesky_text? ||
    saved_change_to_instagram_text? ||
    saved_change_to_threads_text?
  end

  def related_query(count = 12)
    entry_date = if self.is_published?
      self.published_at
    elsif self.is_queued?
      self.publish_date_for_queued
    else
      self.created_at
    end

    related_config = SEARCH_CONFIG[:related_entries]
    recency_config = related_config[:recency]
    proximity_config = related_config[:proximity]

    functions = [
      {
        gauss: {
          published_at: {
            origin: entry_date.iso8601,
            scale: recency_config[:scale],
            decay: recency_config[:decay]
          }
        },
        weight: recency_config[:weight]
      }
    ]

    if es_location.present?
      functions << {
        gauss: {
          es_location: {
            origin: es_location,
            scale: proximity_config[:scale],
            decay: proximity_config[:decay]
          }
        },
        filter: { exists: { field: 'es_location' } },
        weight: proximity_config[:weight]
      }
    end

    {
      query: {
        function_score: {
          query: {
            bool: {
              must: [
                { term: { blog_id: self.blog_id } },
                { term: { status: 'published' } },
                { range: { photos_count: { gt: 0 } } }
              ],
              must_not: {
                term: { id: self.id }
              },
              should: [
                { match: { es_tag_slugs: { query: tag_slugs_for_context('tags'), boost: 3 } } },
                { match: { es_tag_slugs: { query: tag_slugs_for_context('locations'), boost: 2 } } },
                { match: { es_tag_slugs: { query: tag_slugs_for_context('styles'), boost: 1 } } }
              ].reject { |clause| clause[:match][:es_tag_slugs][:query].blank? }
            }
          },
          functions: functions,
          boost_mode: related_config[:boost_mode]
        }
      },
      sort: [
        '_score',
        { published_at: 'desc' }
      ],
      size: count
    }
  end
end
