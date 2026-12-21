module Types
  class EntryType < Types::BaseObject
    field :id, ID, null: false
    field :body, String, null: true, description: "The body of the entry, as entered by the author, in Markdown"
    field :formatted_body, String, null: true, description: "The body of the entry, formatted in HTML"
    field :plain_caption, String, null: true, description: "A plain text caption for this entry"
    field :modified_at, String, null: false, description: "Date & time the entry was last publicly modified"
    field :photos_count, Integer, null: false, description: "Number of photos in this entry"
    field :plain_body, String, null: true, description: "The body of the entry, in plain text"
    field :plain_title, String, null: false, description: "The title of the entry, in plain text"
    field :instagram_caption, String, null: true, description: "An Instagram-friendly caption for this entry"
    field :bluesky_caption, String, null: true, description: "A Bluesky-friendly caption for this entry"
    field :mastodon_caption, String, null: true, description: "A Mastodon-friendly caption for this entry"
    field :threads_caption, String, null: true, description: "A Threads-friendly caption for this entry"
    field :preview_hash, String, null: false, description: "A unique identifier for unpublished entries"
    field :published_at, String, null: true, description: "Date & time the entry was published at"
    field :short_url, String, null: true, method: :short_permalink_url, description: "Shorter version of the permalink URL for the entry"
    field :slug, String, null: false, description: "The slug at the end of the entry's URL"
    field :status, String, null: false, description: "The publish status of the entry"
    field :title, String, null: false, description: "The title of the entry, as entered by the author"
    field :url, String, null: false, method: :permalink_url, description: "Permalink URL for the entry"
    field :content_warning, String, null: true, method: :content_warning, description: "Content warning for this entry"
    field :is_sensitive, Boolean, null: false, method: :is_sensitive, description: "Whether or not the entry contains sensitive content"
    field :show_location, Boolean, null: false, description: "Whether or not to show location information for this entry"
    field :user, Types::UserType, null: false, description: "The author of this entry"
    field :tags, [Types::TagType], null: true, description: "The list of tags this entry is tagged with"
    field :photos, [Types::PhotoType], null: true, description: "The list of photos in this entry"
    field :related, [Types::EntryType], null: true, description: "A list of additional entries related to the entry"
    field :blog, Types::BlogType, null: false, description: "The blog this entry was published in"

    # Each related lookup costs an Elasticsearch query plus a database query, and
    # max_complexity doesn't scale with list sizes, so a single request could fan
    # out into thousands of them by nesting related inside related or aliasing it
    # many times. Related entries can't have related entries of their own, and a
    # request gets a fixed budget of lookups.
    MAX_RELATED_LOOKUPS = 20

    # Entries lead back to their blog, and the blog to 100 more entries, so each
    # level of nesting would multiply the last by 100. The flag only reaches the
    # fields below this one.
    def blog
      context.scoped_set!(:inside_entry, true)
      object.blog
    end

    def tags
      object.combined_tags
    end

    def related
      related_entries = context[:related_entries] ||= Set.new.compare_by_identity
      raise GraphQL::ExecutionError, "Related entries can't be nested" if related_entries.include?(object)

      context[:related_lookups] = context[:related_lookups].to_i + 1
      raise GraphQL::ExecutionError, "Too many related entry lookups" if context[:related_lookups] > MAX_RELATED_LOOKUPS

      object.related&.tap { |entries| related_entries.merge(entries) }
    end
  end
end
