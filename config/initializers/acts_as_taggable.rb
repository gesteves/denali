ActsAsTaggableOn.remove_unused_tags = true
ActsAsTaggableOn::Tag.class_eval do
  before_save { |tag| tag.slug = ActsAsTaggableOn::Tag.slug_for(name) if name_changed? }

  # `parameterize` drops everything outside Latin script, leaving names like
  # "東京" or "🌋" with a blank slug that no tag URL can be built from. Those keep
  # their letters and digits instead, and names with neither get a digest.
  def self.slug_for(name)
    name.parameterize.presence ||
      name.unicode_normalize(:nfc).downcase.gsub(/[^\p{L}\p{M}\p{N}]+/, '-').gsub(/\A-+|-+\z/, '').presence ||
      "tag-#{Digest::SHA256.hexdigest(name)[0, 12]}"
  end

  def to_param
    slug
  end

  # Default contexts for filtering tags in discovery features
  # Equipment/styles tags are so common they overwhelm other results (every photo is color or B&W,
  # every photo has a camera brand, etc.), so we exclude them by default from discovery features.
  DEFAULT_CONTEXTS = ['tags', 'locations'].freeze
  DEFAULT_EXCLUDE_CONTEXTS = ['equipment', 'styles'].freeze

  # Scope to filter tags by context
  # @param contexts [Array<String>, nil] Only include tags used in these contexts (nil = all)
  # @param exclude_contexts [Array<String>, nil] Exclude tags used in these contexts (nil = none)
  scope :for_contexts, ->(contexts: nil, exclude_contexts: nil) {
    # Subqueries, so the database does the filtering instead of every tag ID
    # coming back to Ruby and going out again in an IN list. The NOT NULL keeps a
    # stray tagging from turning NOT IN into "matches nothing".
    tag_ids_in = ->(context) { ActsAsTaggableOn::Tagging.where(context: context).where.not(tag_id: nil).select(:tag_id) }

    scope = all
    scope = scope.where(id: tag_ids_in.call(contexts)) if contexts.present?
    scope = scope.where.not(id: tag_ids_in.call(exclude_contexts)) if exclude_contexts.present?
    scope
  }

  # Convenience scope using the default contexts (excludes equipment/styles)
  scope :browsable, -> {
    for_contexts(contexts: DEFAULT_CONTEXTS, exclude_contexts: DEFAULT_EXCLUDE_CONTEXTS)
  }

  # Most popular tags by usage count
  # @param limit [Integer] Maximum number of tags to return
  # @param contexts [Array<String>, nil] Only include tags from these contexts (default: tags, locations)
  # @param exclude_contexts [Array<String>, nil] Exclude tags from these contexts (default: equipment, styles)
  def self.popular(limit: 10, contexts: DEFAULT_CONTEXTS, exclude_contexts: DEFAULT_EXCLUDE_CONTEXTS)
    for_contexts(contexts: contexts, exclude_contexts: exclude_contexts)
      .order(taggings_count: :desc)
      .limit(limit)
  end

  # Most recently used tags (by most recent tagging date)
  # @param limit [Integer] Maximum number of tags to return
  # @param contexts [Array<String>, nil] Only include tags from these contexts (default: tags, locations)
  # @param exclude_contexts [Array<String>, nil] Exclude tags from these contexts (default: equipment, styles)
  def self.most_recently_used(limit: 10, contexts: DEFAULT_CONTEXTS, exclude_contexts: DEFAULT_EXCLUDE_CONTEXTS)
    for_contexts(contexts: contexts, exclude_contexts: exclude_contexts)
      .joins(:taggings)
      .group('tags.id')
      .order('MAX(taggings.created_at) DESC')
      .limit(limit)
  end

  # Find tags that frequently co-occur with the given tag using Elasticsearch
  # Returns tags ordered by how often they appear together with the source tag.
  # Returns an empty array if Elasticsearch is unavailable.
  # @param tag [ActsAsTaggableOn::Tag, String] The tag to find related tags for
  # @param limit [Integer] Maximum number of tags to return
  # @param contexts [Array<String>, nil] Only include tags from these contexts (default: tags, locations)
  # @param exclude_contexts [Array<String>, nil] Exclude tags from these contexts (default: equipment, styles)
  def self.related_to(tag, limit: 10, contexts: DEFAULT_CONTEXTS, exclude_contexts: DEFAULT_EXCLUDE_CONTEXTS)
    return [] unless tag.present?

    tag_name = tag.is_a?(ActsAsTaggableOn::Tag) ? tag.name : tag.to_s

    search_def = {
      size: 0,
      query: {
        bool: {
          must: [
            { term: { status: 'published' } },
            { term: { tag_names: tag_name } }
          ]
        }
      },
      aggs: {
        co_occurring_tags: {
          terms: {
            field: 'tag_names',
            size: limit * 3, # Fetch extra to account for filtering
            exclude: tag_name
          }
        }
      }
    }

    begin
      results = Entry.search(search_def)
      return [] unless results.response.aggregations&.co_occurring_tags&.buckets

      tag_names = results.response.aggregations.co_occurring_tags.buckets.map { |b| b['key'] }
      return [] if tag_names.empty?

      # Filter by contexts and preserve ES frequency order
      tags_by_name = for_contexts(contexts: contexts, exclude_contexts: exclude_contexts)
        .where(name: tag_names)
        .index_by(&:name)
      tag_names.map { |name| tags_by_name[name] }.compact.take(limit)
    rescue => e
      Rails.logger.error "Tag.related_to failed: #{e.message}"
      []
    end
  end

  # Find tags matching a search query using fuzzy text matching and synonyms
  # Useful for suggesting tags when a search returns no results.
  # By default includes ALL tags (including equipment/styles) because if someone
  # searches "b&w", we want to show them the "black & white" tag.
  # Leverages synonyms defined in config/search.yml via the search_analyzer on es_tags.
  # Returns an empty array if Elasticsearch is unavailable.
  # @param query [String] The search query
  # @param limit [Integer] Maximum number of tags to return
  # @param contexts [Array<String>, nil] Only include tags from these contexts (default: nil = all)
  # @param exclude_contexts [Array<String>, nil] Exclude tags from these contexts (default: nil = none)
  def self.matching(query, limit: 10, contexts: nil, exclude_contexts: nil)
    return [] if query.blank?

    search_def = {
      size: 0,
      query: {
        bool: {
          must: [
            { term: { status: 'published' } }
          ],
          should: [
            # Exact match on tag names (highest priority)
            { term: { tag_names: { value: query, boost: 3 } } },
            # Fuzzy match on tag text (uses search_analyzer with synonyms)
            { match: { es_tags: { query: query, fuzziness: 'AUTO', boost: 2 } } },
            # Match on tag slugs (handles hyphenated searches)
            { match: { es_tag_slugs: { query: query.parameterize.gsub('-', ''), fuzziness: 'AUTO' } } }
          ],
          minimum_should_match: 1
        }
      },
      aggs: {
        matching_tags: {
          terms: {
            field: 'tag_names',
            size: limit * 3 # Fetch extra to account for filtering
          }
        }
      }
    }

    begin
      results = Entry.search(search_def)
      return [] unless results.response.aggregations&.matching_tags&.buckets

      tag_names = results.response.aggregations.matching_tags.buckets.map { |b| b['key'] }
      return [] if tag_names.empty?

      # Filter by contexts (if specified) and preserve ES frequency order
      tags_by_name = for_contexts(contexts: contexts, exclude_contexts: exclude_contexts)
        .where(name: tag_names)
        .index_by(&:name)
      tag_names.map { |name| tags_by_name[name] }.compact.take(limit)
    rescue => e
      Rails.logger.error "Tag.matching failed: #{e.message}"
      []
    end
  end

  # Instance method: find tags related to this tag
  # @param limit [Integer] Maximum number of tags to return
  # @param contexts [Array<String>, nil] Only include tags from these contexts (default: tags, locations)
  # @param exclude_contexts [Array<String>, nil] Exclude tags from these contexts (default: equipment, styles)
  def related_tags(limit: 10, contexts: DEFAULT_CONTEXTS, exclude_contexts: DEFAULT_EXCLUDE_CONTEXTS)
    self.class.related_to(self, limit: limit, contexts: contexts, exclude_contexts: exclude_contexts)
  end
end
