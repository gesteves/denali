class PublishSchedule < ApplicationRecord
  belongs_to :blog, touch: true, counter_cache: true, optional: true

  validates :hour, inclusion: { in: 0..23 }, uniqueness: { scope: :blog_id }
  
  after_save :touch_entries
  before_destroy :touch_entries
  
  def touch_entries
    self.blog.entries.queued.touch_all
  end
end
