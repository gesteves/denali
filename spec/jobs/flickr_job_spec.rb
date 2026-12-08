require 'rails_helper'

RSpec.describe FlickrJob, type: :worker do
  let(:blog) { create(:blog) }
  let(:user) { create(:user) }
  let!(:flickr_account) { create(:social_account, :flickr, user: user) }
  let(:entry) { create(:entry, :published, :with_photo, blog: blog, user: user) }
  let(:photo) { entry.photos.first }

  before do
    attach_image_to_photo(photo)
    allow(Rails.env).to receive(:production?).and_return(true)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('FLICKR_CONSUMER_KEY').and_return('consumer_key')
    allow(ENV).to receive(:[]).with('FLICKR_CONSUMER_SECRET').and_return('consumer_secret')
  end

  describe '#perform' do
    it 'returns early in non-production environment' do
      allow(Rails.env).to receive(:production?).and_return(false)
      expect(FlickRaw::Flickr).not_to receive(:new)
      described_class.new.perform(photo.id)
    end

    it 'returns early when consumer credentials are missing' do
      allow(ENV).to receive(:[]).with('FLICKR_CONSUMER_KEY').and_return(nil)
      expect(FlickRaw::Flickr).not_to receive(:new)
      described_class.new.perform(photo.id)
    end

    it 'returns early when user has no Flickr account' do
      flickr_account.destroy
      expect(FlickRaw::Flickr).not_to receive(:new)
      described_class.new.perform(photo.id)
    end

    it 'uploads photo to Flickr using connected account' do
      flickr = instance_double(FlickRaw::Flickr)
      allow(FlickRaw::Flickr).to receive(:new).and_return(flickr)
      allow(flickr).to receive(:access_token=)
      allow(flickr).to receive(:access_secret=)
      allow(flickr).to receive(:upload_photo).and_return('123456')
      allow(URI).to receive(:open).and_yield(double(path: '/tmp/photo.jpg'))
      allow_any_instance_of(Entry).to receive(:flickr_groups).and_return([])
      allow_any_instance_of(Entry).to receive(:flickr_albums).and_return([])

      expect(flickr).to receive(:upload_photo)
      described_class.new.perform(photo.id)
    end

    it "doesn't upload the photo again on a retry after the upload went through" do
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      flickr = instance_double(FlickRaw::Flickr)
      allow(FlickRaw::Flickr).to receive(:new).and_return(flickr)
      allow(flickr).to receive(:access_token=)
      allow(flickr).to receive(:access_secret=)
      allow(URI).to receive(:open).and_yield(double(path: '/tmp/photo.jpg'))
      allow_any_instance_of(Entry).to receive(:flickr_groups).and_return(['https://flickr.com/groups/test'])
      allow_any_instance_of(Entry).to receive(:flickr_albums).and_return([])
      expect(flickr).to receive(:upload_photo).once.and_return('123456')

      attempt = -> { described_class.new.tap { |job| job.jid = 'jid-1' }.perform(photo.id) }
      allow(FlickrGroupJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)
      expect { attempt.call }.to raise_error(RedisClient::CannotConnectError)

      allow(FlickrGroupJob).to receive(:perform_async).and_call_original
      attempt.call

      expect(FlickrGroupJob.jobs.first['args']).to eq(['123456', 'https://flickr.com/groups/test', user.id])
    ensure
      Rails.cache = original
    end

    it 'does nothing for an entry that is no longer published' do
      photo.entry.update_columns(status: 'draft')
      expect(FlickRaw::Flickr).not_to receive(:new)

      described_class.new.perform(photo.id)
    end

    it 'enqueues group and album workers with user_id after upload' do
      flickr = instance_double(FlickRaw::Flickr)
      allow(FlickRaw::Flickr).to receive(:new).and_return(flickr)
      allow(flickr).to receive(:access_token=)
      allow(flickr).to receive(:access_secret=)
      allow(flickr).to receive(:upload_photo).and_return('123456')
      allow(URI).to receive(:open).and_yield(double(path: '/tmp/photo.jpg'))
      allow_any_instance_of(Entry).to receive(:flickr_groups).and_return(['https://flickr.com/groups/test'])
      allow_any_instance_of(Entry).to receive(:flickr_albums).and_return(['https://flickr.com/albums/test'])

      described_class.new.perform(photo.id)

      expect(FlickrGroupJob.jobs.size).to eq(1)
      expect(FlickrGroupJob.jobs.first['args']).to eq(['123456', 'https://flickr.com/groups/test', user.id])
      expect(FlickrAlbumJob.jobs.size).to eq(1)
      expect(FlickrAlbumJob.jobs.first['args']).to eq(['123456', 'https://flickr.com/albums/test', user.id])
    end
  end
end
