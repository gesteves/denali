require 'rails_helper'

RSpec.describe InstagramStoryJob, type: :worker do
  let(:blog) { create(:blog) }
  let(:user) { create(:user) }
  let(:entry) { create(:entry, :published, :with_photo, blog: blog, user: user) }
  let!(:instagram_account) { create(:social_account, :instagram, user: user) }

  around do |example|
    # The job keeps its progress between attempts in the cache, which the test environment doesn't.
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = original
  end

  # One attempt of the same job, as Sidekiq's retries make them: the same jid each time.
  def attempt(crop = false)
    job = described_class.new
    job.jid = 'jid-1'
    job.perform(entry.id, crop)
  end

  before do
    allow_any_instance_of(Photo).to receive(:warm_cache)
    entry.photos.each { |p| attach_image_to_photo(p) }
    allow(Rails.env).to receive(:production?).and_return(true)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('INSTAGRAM_APP_ID').and_return('app_id')
    allow(ENV).to receive(:[]).with('INSTAGRAM_APP_SECRET').and_return('app_secret')
  end

  describe '#perform' do
    it 'returns early in non-production environment' do
      allow(Rails.env).to receive(:production?).and_return(false)
      expect(Instagram).not_to receive(:new)
      described_class.new.perform(entry.id)
    end

    it 'returns early when credentials are missing' do
      allow(ENV).to receive(:[]).with('INSTAGRAM_APP_ID').and_return(nil)
      expect(Instagram).not_to receive(:new)
      described_class.new.perform(entry.id)
    end

    it 'returns early for non-photo entries' do
      text_entry = create(:entry, :published, blog: blog, user: user)
      expect(Instagram).not_to receive(:new)
      described_class.new.perform(text_entry.id)
    end

    it 'returns early when user has no connected Instagram account' do
      instagram_account.destroy
      expect(Instagram).not_to receive(:new)
      described_class.new.perform(entry.id)
    end

    it 'initializes Instagram with the connected social account' do
      instagram = instance_double(Instagram, create_story_container: 'story_1')
      allow_any_instance_of(Photo).to receive(:instagram_story_url).and_return('https://example.com/photo.jpg')

      expect(Instagram).to receive(:new).with(
        app_id: 'app_id',
        app_secret: 'app_secret',
        social_account: instagram_account
      ).and_return(instagram)

      expect { attempt }.to raise_error(MetaContainerPendingError)
    end

    context 'across attempts' do
      let(:instagram) { instance_double(Instagram) }

      before do
        allow(Instagram).to receive(:new).and_return(instagram)
        allow_any_instance_of(Photo).to receive(:instagram_story_url).and_return('https://example.com/photo.jpg')
      end

      it 'creates the container, then publishes it once Meta has processed it' do
        expect(instagram).to receive(:create_story_container).once.with(photo_url: 'https://example.com/photo.jpg').and_return('story_1')
        expect { attempt }.to raise_error(MetaContainerPendingError)

        allow(instagram).to receive(:container_status).with('story_1').and_return({ 'code' => 'IN_PROGRESS' })
        expect { attempt }.to raise_error(MetaContainerPendingError)

        allow(instagram).to receive(:container_status).with('story_1').and_return({ 'code' => 'FINISHED' })
        expect(instagram).to receive(:publish_container).once.with('story_1')
        attempt
      end

      # The response to the publish never arrived, so the attempt failed and was retried.
      it "doesn't post the story twice when an attempt fails after publishing" do
        allow(instagram).to receive(:create_story_container).and_return('story_1')
        expect { attempt }.to raise_error(MetaContainerPendingError)

        allow(instagram).to receive(:container_status).and_return({ 'code' => 'FINISHED' })
        allow(instagram).to receive(:publish_container).and_raise(Net::ReadTimeout)
        expect { attempt }.to raise_error(Net::ReadTimeout)

        allow(instagram).to receive(:container_status).and_return({ 'code' => 'PUBLISHED' })
        expect(instagram).not_to receive(:create_story_container)
        expect(instagram).not_to receive(:publish_container)
        attempt
      end

      it 'does nothing more once the story is published' do
        allow(instagram).to receive(:create_story_container).and_return('story_1')
        expect { attempt }.to raise_error(MetaContainerPendingError)
        allow(instagram).to receive(:container_status).and_return({ 'code' => 'FINISHED' })
        allow(instagram).to receive(:publish_container)
        attempt

        expect(Instagram).not_to receive(:new)
        attempt
      end

      it 'starts over with a new container when Meta fails one, up to a point' do
        allow(instagram).to receive(:create_story_container).and_return('story_1', 'story_2', 'story_3')
        allow(instagram).to receive(:container_status).and_return({ 'code' => 'ERROR', 'error' => 'bad image' })

        3.times { expect { attempt }.to raise_error(MetaContainerPendingError) }
        expect { attempt }.to raise_error(MetaContainerFailedError)
      end
    end

    it 'passes crop parameter to photo URL' do
      instagram = instance_double(Instagram, create_story_container: 'story_1')
      allow(Instagram).to receive(:new).and_return(instagram)

      expect_any_instance_of(Photo).to receive(:instagram_story_url).with(crop: true).and_return('https://example.com/photo.jpg')
      expect { attempt(true) }.to raise_error(MetaContainerPendingError)
    end

    it 'does nothing for an entry that was deleted' do
      expect(Instagram).not_to receive(:new)
      expect { described_class.new.perform(999_999) }.not_to raise_error
    end
  end

  describe 'retries' do
    it 'gives up after six hours rather than retrying for weeks' do
      expect(described_class.get_sidekiq_options['retry_for']).to eq(6.hours.to_i)
    end

    # Until the account is reconnected, every attempt gets the same answer.
    it 'gives up on a token Meta refuses' do
      expect(described_class.retry_delay(1, MetaAuthError.new)).to eq(:discard)
    end

    it 'comes back in a few seconds while Meta is processing the image' do
      expect(described_class.retry_delay(1, MetaContainerPendingError.new)).to eq(described_class::PENDING_DELAY)
    end

    it 'gives up on an image Meta keeps failing' do
      expect(described_class.retry_delay(1, MetaContainerFailedError.new)).to eq(:discard)
    end
  end
end
