module Types
  class BaseObject < GraphQL::Schema::Object
    # Pagination arguments end up in LIMIT/OFFSET and Elasticsearch's `from`,
    # where zero or negative values raise, so they're clamped to sane ranges.
    PREPARE_PAGE = ->(page, _ctx) { [page, 1].max }
    PREPARE_COUNT = ->(count, _ctx) { count.clamp(1, 100) }

    # Neither max_depth nor max_complexity accounts for list sizes, so a request
    # also gets a fixed budget of entry pages, however it aliases them.
    MAX_ENTRY_PAGES = 10

    private

    def count_entry_page!
      raise GraphQL::ExecutionError, "Entries can't be nested inside an entry" if context[:inside_entry]

      context[:entry_pages] = context[:entry_pages].to_i + 1
      raise GraphQL::ExecutionError, "Too many pages of entries" if context[:entry_pages] > MAX_ENTRY_PAGES
    end
  end
end
