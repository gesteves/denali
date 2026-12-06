require 'rails_helper'

RSpec.describe Admin::EntriesHelper, type: :helper do
  let(:blog) { create(:blog) }
  let(:user) { create(:user) }

  # A page refresh morphs an <img> it can match by id, and shows the old image stretched to the
  # new one's size until that loads, so the id changes with the image.
  describe '#admin_entry_image_id' do
    let(:entry) { create(:entry, :draft, blog: blog, user: user) }

    it 'stands for the placeholder before the photo has dimensions' do
      photo = create(:photo, :with_image, entry: entry)
      allow(photo).to receive(:has_dimensions?).and_return(false)

      expect(view_helper.admin_entry_image_id(entry, photo)).to eq("entry_#{entry.id}_image_placeholder")
    end

    it 'stands for the placeholder for an entry without photos' do
      expect(view_helper.admin_entry_image_id(entry, nil)).to eq("entry_#{entry.id}_image_placeholder")
    end

    it "changes with the photo's file" do
      photo = create(:photo, :with_image, entry: entry)
      allow(photo).to receive(:has_dimensions?).and_return(true)
      before = view_helper.admin_entry_image_id(entry, photo)
      expect(before).to eq("entry_#{entry.id}_image_#{photo.image.blob.id}")

      photo.image.attach(io: File.open(Rails.root.join('spec/fixtures/images/rusty.jpg')), filename: 'other.jpg', content_type: 'image/jpeg')

      expect(view_helper.admin_entry_image_id(entry, photo)).not_to eq(before)
    end
  end

  describe '#admin_entry_cache_key' do
    it 'is just the entry for entries that are not queued' do
      entry = create(:entry, :published, blog: blog, user: user)
      expect(view_helper.admin_entry_cache_key(entry)).to eq(entry)
    end

    # The queued date moves with the clock and the schedule, neither of which
    # touches the entry, so a card cached yesterday would show yesterday's date.
    it 'changes from one day to the next for a queued entry' do
      entry = create(:entry, :queued, blog: blog, user: user)
      today = view_helper.admin_entry_cache_key(entry)

      travel 1.day do
        expect(view_helper.admin_entry_cache_key(entry)).not_to eq(today)
      end
    end

    it 'changes when a publishing time passes' do
      entry = create(:entry, :queued, blog: blog, user: user)
      create(:publish_schedule, blog: blog, hour: 10)

      travel_to Time.current.in_time_zone(blog.time_zone).change(hour: 9) do
        before_key = view_helper.admin_entry_cache_key(entry)
        travel 2.hours
        expect(view_helper.admin_entry_cache_key(entry)).not_to eq(before_key)
      end
    end
  end

  # The helper memoizes per view, so each check after time moves needs a fresh one.
  def view_helper
    view = Class.new(ActionView::Base) { include Admin::EntriesHelper }.empty
    view.instance_variable_set(:@photoblog, Blog.find(blog.id))
    view
  end
end
