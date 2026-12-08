require 'rails_helper'

RSpec.describe "Admin::Entries", type: :request do
  let(:user) { create(:user, uid: 'test_uid_123') }
  let!(:blog) { Blog.first || create(:blog) }
  let(:entry) { create(:entry, :published, :with_photo, blog: blog, user: user) }

  before do
    # Ensure exactly 2 webhooks for the blog
    blog.webhooks.destroy_all
    create_list(:webhook, 2, blog: blog)
    # Sign in
    sign_in_as(user)
    # Set up entry with tag and photo
    entry.photos.each { |p| attach_image_to_photo(p) }
    entry.tag_list = 'Washington'
    entry.save!
  end

  describe "GET /admin/entries (index)" do
    it "renders successfully" do
      get admin_entries_path
      expect(response).to have_http_status(:success)
    end
  end

  # Background jobs refresh the pages that show entry cards as they change the entries.
  describe "live refreshes" do
    it "subscribes the entry's page to its stream and morphs on refresh" do
      get admin_entry_path(entry)

      expect(response.body).to include('<turbo-cable-stream-source')
      expect(response.body).to include(Turbo::StreamsChannel.signed_stream_name(entry))
      expect(response.body).to include('<meta name="turbo-refresh-method" content="morph">')
      expect(response.body).to include('<meta name="turbo-refresh-scroll" content="preserve">')
      expect(response.body).to include('<meta name="action-cable-url"')
    end

    # So a refresh moves a card, and its subscription, rather than rewriting each card below one
    # that's added with its neighbor's.
    it "gives the card and its subscription ids" do
      get admin_entry_path(entry)

      expect(response.body).to include(%(id="entry_#{entry.id}"))
      expect(response.body).to include(%(id="stream_entry_#{entry.id}"))
    end

    it "subscribes a list page to each entry on it" do
      draft = create(:entry, :draft, :with_photo, blog: blog, user: user)
      draft.photos.each { |p| attach_image_to_photo(p) }

      get drafts_admin_entries_path

      expect(response.body).to include(Turbo::StreamsChannel.signed_stream_name(draft))
      expect(response.body).to include('<meta name="turbo-refresh-method" content="morph">')
    end

    # It has no card, and so no subscription, for an entry that's new to it.
    it "subscribes a list page to the blog's entries" do
      get queued_admin_entries_path

      expect(response.body).to include(Turbo::StreamsChannel.signed_stream_name(Entry.list_stream_for(blog)))
    end

    it "keeps the entry's own page off the blog's entries" do
      get admin_entry_path(entry)

      expect(response.body).not_to include(Turbo::StreamsChannel.signed_stream_name(Entry.list_stream_for(blog)))
    end
  end

  describe "post-action redirect" do
    it "returns to a same-host referer" do
      get admin_entry_path(entry), headers: { 'Referer' => 'http://www.example.com/admin/entries/drafts' }
      delete admin_entry_path(entry)
      expect(response).to redirect_to('http://www.example.com/admin/entries/drafts')
    end

    it "ignores a referer from another host" do
      get admin_entry_path(entry), headers: { 'Referer' => 'https://evil.example.org/phish' }
      delete admin_entry_path(entry)
      expect(response).to redirect_to(admin_entries_path)
    end
  end

  describe "GET /admin/entries/queued" do
    it "renders successfully" do
      get queued_admin_entries_path
      expect(response).to have_http_status(:success)
    end
  end

  describe "GET /admin/entries/drafts" do
    it "renders successfully" do
      get drafts_admin_entries_path
      expect(response).to have_http_status(:success)
    end

    it "renders a draft that has no photos" do
      create(:entry, :draft, blog: blog, user: user)

      get drafts_admin_entries_path

      expect(response).to have_http_status(:success)
    end
  end

  describe "GET /admin/entries/tagged/:tag" do
    it "renders successfully" do
      get admin_tagged_entries_path(tag: 'washington')
      expect(response).to have_http_status(:success)
    end
  end

  # A list open in a tab refreshes as entries leave it, which can take away the page it's on.
  describe "a page past the last one" do
    it "goes to the last page left" do
      create_list(:entry, 11, :draft, blog: blog, user: user)

      get drafts_admin_entries_path(page: 5)

      expect(response).to redirect_to(drafts_admin_entries_path(page: 2))
    end

    it "goes to the first page, without a page number, when that's all there is" do
      create(:entry, :queued, blog: blog, user: user)

      get queued_admin_entries_path(page: 2)

      expect(response).to redirect_to(queued_admin_entries_path)
    end

    it "keeps the rest of the path" do
      get admin_tagged_entries_path(tag: 'washington', page: 2)

      expect(response).to redirect_to(admin_tagged_entries_path(tag: 'washington'))
    end

    it "is left alone when the list is empty" do
      get drafts_admin_entries_path(page: 2)

      expect(response).to have_http_status(:success)
    end

    it "is left alone when it's in range" do
      get admin_entries_path(page: 1)

      expect(response).to have_http_status(:success)
    end
  end

  describe "GET /admin/entries/:id (show)" do
    it "renders successfully" do
      get admin_entry_path(entry)
      expect(response).to have_http_status(:success)
    end
  end

  describe "GET /admin/entries/new" do
    it "renders successfully" do
      get new_admin_entry_path
      expect(response).to have_http_status(:success)
    end

    it "continues from the previous entry" do
      get new_admin_entry_path(continue: true)

      expect(response).to have_http_status(:success)
      expect(response.body).to include(entry.title)
    end

    it "renders when asked to continue with no previous entry" do
      blog.entries.destroy_all

      get new_admin_entry_path(continue: true)

      expect(response).to have_http_status(:success)
    end
  end

  describe "GET /admin/entries/:id/edit" do
    it "renders successfully" do
      get edit_admin_entry_path(entry)
      expect(response).to have_http_status(:success)
    end
  end

  describe "GET /admin/entries/:id/crops" do
    let(:entry_with_photo) { create(:entry, :published, :with_photo, blog: blog, user: user) }

    before do
      entry_with_photo.photos.each { |p| attach_image_to_photo(p) }
    end

    it "renders successfully" do
      get crops_admin_entry_path(entry_with_photo)
      expect(response).to have_http_status(:success)
    end
  end

  # Meta makes us wait while it processes each photo, so these can't run inside the request.
  describe "sharing on Instagram and Threads" do
    it "queues the Instagram post instead of running it in the request" do
      expect(InstagramJob).not_to receive(:perform_inline)
      post instagram_admin_entry_path(entry), params: { text: 'Caption' }, as: :turbo_stream

      expect(response).to have_http_status(:success)
      expect(InstagramJob.jobs.map { |j| j['args'] }).to include([entry.id, 'Caption'])
      expect(response.body).to include('being shared on Instagram')
    end

    it "queues the Threads post instead of running it in the request" do
      expect(ThreadsJob).not_to receive(:perform_inline)
      post threads_admin_entry_path(entry), params: { text: 'Caption' }, as: :turbo_stream

      expect(response).to have_http_status(:success)
      expect(ThreadsJob.jobs.map { |j| j['args'] }).to include([entry.id, 'Caption'])
    end
  end

  describe "PATCH /admin/entries/:id/queue" do
    let(:draft_entry) { create(:entry, :draft, blog: blog, user: user) }

    it "queues the entry" do
      patch queue_admin_entry_path(draft_entry)
      draft_entry.reload
      expect(draft_entry).to be_is_queued
      expect(draft_entry.position).not_to be_nil
    end
  end

  describe "PATCH /admin/entries/:id/draft" do
    let(:queued_entry) { create(:entry, :queued, blog: blog, user: user) }

    it "drafts the entry" do
      patch draft_admin_entry_path(queued_entry)
      queued_entry.reload
      expect(queued_entry).to be_is_draft
      expect(queued_entry.position).to be_nil
    end
  end

  describe "PATCH /admin/entries/:id/publish" do
    let(:draft_entry) { create(:entry, :draft, blog: blog, user: user) }

    it "publishes the entry" do
      patch publish_admin_entry_path(draft_entry)
      draft_entry.reload
      expect(draft_entry).to be_is_published
      expect(draft_entry.position).to be_nil
    end
  end

  describe "POST /admin/entries (create)" do
    let(:image_file) { fixture_file_upload(Rails.root.join('spec/fixtures/images/rusty.jpg'), 'image/jpeg') }

    before do
      # Clear any jobs from previous setup
      WebhookJob.jobs.clear
      FlickrJob.jobs.clear
    end

    it "creates published entries" do
      initial_webhook_count = WebhookJob.jobs.size
      initial_flickr_count = FlickrJob.jobs.size

      expect {
        post admin_entries_path, params: {
          entry: {
            title: 'Published',
            status: 'published',
            photos_attributes: [{ image: image_file }],
            post_to_flickr: false
          }
        }
      }.to change(Entry, :count).by(1)

      expect(FlickrJob.jobs.size - initial_flickr_count).to eq(0)
      expect(WebhookJob.jobs.size - initial_webhook_count).to eq(2)

      new_entry = Entry.last
      expect(new_entry).to be_is_published
      expect(new_entry.photos.count).to eq(1)
      expect(new_entry.photos.first.image).to be_attached
    end

    it "creates draft entries" do
      initial_webhook_count = WebhookJob.jobs.size
      initial_flickr_count = FlickrJob.jobs.size

      expect {
        post admin_entries_path, params: {
          entry: {
            title: 'Draft',
            status: 'draft',
            photos_attributes: [{ image: image_file }]
          }
        }
      }.to change(Entry, :count).by(1)

      expect(FlickrJob.jobs.size - initial_flickr_count).to eq(0)
      expect(WebhookJob.jobs.size - initial_webhook_count).to eq(0)

      new_entry = Entry.last
      expect(new_entry).to be_is_draft
    end

    it "creates queued entries" do
      initial_webhook_count = WebhookJob.jobs.size
      initial_flickr_count = FlickrJob.jobs.size

      expect {
        post admin_entries_path, params: {
          entry: {
            title: 'Queued',
            status: 'queued',
            photos_attributes: [{ image: image_file }]
          }
        }
      }.to change(Entry, :count).by(1)

      expect(FlickrJob.jobs.size - initial_flickr_count).to eq(0)
      expect(WebhookJob.jobs.size - initial_webhook_count).to eq(0)

      new_entry = Entry.last
      expect(new_entry).to be_is_queued
      expect(new_entry.position).not_to be_nil
    end
  end

  # The form is submitted by Turbo, which only renders a response to a form
  # submission if it's a redirect or a 4xx/5xx.
  describe "invalid submissions" do
    it "re-renders the new form with 422" do
      post admin_entries_path, params: { entry: { title: '', status: 'draft' } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('couldn’t be saved')
    end

    it "re-renders the edit form with 422" do
      patch admin_entry_path(entry), params: { entry: { title: '' } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('couldn’t be updated')
    end
  end

  describe "PATCH /admin/entries/:id (update)" do
    it "updates the entry" do
      patch admin_entry_path(entry), params: { entry: { title: 'Updated Title' } }
      expect(response).to redirect_to(admin_entry_path(entry))
      entry.reload
      expect(entry.title).to eq('Updated Title')
    end

    # Re-running them on every edit is wasted work, and used to overwrite the
    # park chosen in the form with the one in the file.
    it "doesn't reprocess photos whose image didn't change" do
      Sidekiq::Worker.clear_all
      patch admin_entry_path(entry), params: { entry: { title: 'Updated Title' } }

      expect(PhotoExifJob.jobs).to be_empty
      expect(ColorDetectionJob.jobs).to be_empty
      expect(BlurhashJob.jobs).to be_empty
    end

    it "reprocesses a photo whose image was replaced" do
      photo = entry.photos.first
      Sidekiq::Worker.clear_all
      patch admin_entry_path(entry), params: { entry: { photos_attributes: { '0' => {
        id: photo.id, image: fixture_file_upload(Rails.root.join('spec/fixtures/images/rusty.jpg'), 'image/jpeg')
      } } } }

      expect(PhotoExifJob.jobs.map { |j| j['args'] }).to eq([[photo.id]])
    end

    it "updates modified_at" do
      original_modified_at = entry.modified_at
      travel(1.second) { patch admin_entry_path(entry), params: { entry: { title: 'Updated' } } }
      entry.reload
      expect(entry.modified_at).not_to eq(original_modified_at)
    end
  end

  describe "POST /admin/entries/queued/update" do
    let!(:first) { create(:entry, :queued, blog: blog, user: user) }
    let!(:second) { create(:entry, :queued, blog: blog, user: user) }

    it "reorders the queue" do
      post '/admin/entries/queued/update', params: { entry_ids: [second.id, first.id] }, as: :json

      expect(response).to have_http_status(:success)
      expect(second.reload.position).to eq(1)
      expect(first.reload.position).to eq(2)
    end

    it "skips IDs that are no longer in the queue" do
      post '/admin/entries/queued/update', params: { entry_ids: [entry.id, 999_999, second.id, first.id] }, as: :json

      expect(response).to have_http_status(:success)
      expect(second.reload.position).to eq(1)
      expect(first.reload.position).to eq(2)
    end

    it "doesn't crash without entry IDs" do
      post '/admin/entries/queued/update', params: {}, as: :json
      expect(response).to have_http_status(:success)
    end

    it "properly sorts queue" do
      entry1 = create(:entry, :queued, blog: blog, user: user, position: 1)
      entry2 = create(:entry, :queued, blog: blog, user: user, position: 2)
      entry3 = create(:entry, :queued, blog: blog, user: user, position: 3)
      entry4 = create(:entry, :queued, blog: blog, user: user, position: 4)

      ids = [entry4.id, entry3.id, entry2.id, entry1.id]
      post admin_entries_queued_update_path, params: { entry_ids: ids }, as: :json

      expect(response).to have_http_status(:success)

      [entry1, entry2, entry3, entry4].each(&:reload)

      expect(entry4.position).to eq(1)
      expect(entry3.position).to eq(2)
      expect(entry2.position).to eq(3)
      expect(entry1.position).to eq(4)
    end
  end

  describe "GET /admin/entries/queued/organize" do
    it "renders successfully" do
      get admin_entries_queued_organize_path
      expect(response).to have_http_status(:success)
    end
  end

  describe "GET /admin/entries/random/:platform/:schedule_name" do
    it "renders successfully for a valid schedule and platform" do
      get admin_randomly_shareable_path(platform: 'bluesky', schedule_name: 'random_landscape')
      expect(response).to have_http_status(:success)
    end

    it "returns 404 for a nonexistent schedule name" do
      get admin_randomly_shareable_path(platform: 'bluesky', schedule_name: 'nonexistent')
      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 for a schedule that is not a RandomShareJob" do
      get admin_randomly_shareable_path(platform: 'bluesky', schedule_name: 'publish_queued_entries')
      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 for an invalid platform" do
      get admin_randomly_shareable_path(platform: 'twitter', schedule_name: 'random_landscape')
      expect(response).to have_http_status(:not_found)
    end
  end
end
