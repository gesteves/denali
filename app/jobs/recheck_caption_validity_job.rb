# Checks again whether every photo entry's captions fit the networks' limits.
#
# CaptionValidityJob does it for one entry when the entry or its photos change. But the captions
# also carry hashtags from the blog's tag customizations, and nothing about an entry changes when
# one of those does. An entry whose flag has gone stale as "too long" never gets another look,
# because the random shares only ever check the entries whose flags say they fit.
class RecheckCaptionValidityJob < ApplicationJob
  sidekiq_options queue: 'low'

  # Editing customizations tends to come in runs, and one pass afterwards covers them all.
  DEBOUNCE = 5.minutes

  # @param blog_id [Integer]
  # @return [void]
  def self.enqueue(blog_id)
    enqueue_debounced(blog_id, window: DEBOUNCE)
  end

  def perform(blog_id)
    Entry.where(blog_id: blog_id).photo_entries.in_batches(of: 500) do |batch|
      CaptionValidityJob.perform_bulk(batch.pluck(:id).map { |id| [id] })
    end
  end
end
