class PublishSchedule < ApplicationRecord
  belongs_to :blog, touch: true, counter_cache: true, optional: true

  validates :hour, inclusion: { in: 0..23 }, uniqueness: { scope: :blog_id }
  
  after_save :touch_entries
  before_destroy :touch_entries
  
  # The queued entries show the dates the schedules give them, so their cards are stale once a
  # schedule changes. touch_all skips callbacks, so the admin's open lists are told separately.
  def touch_entries
    return if self.blog.blank?

    self.blog.entries.queued.touch_all
    Turbo::StreamsChannel.broadcast_refresh_later_to(*Entry.list_stream_for(self.blog))
  end
end
