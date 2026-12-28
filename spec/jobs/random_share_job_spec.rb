require 'rails_helper'

RSpec.describe RandomShareJob, type: :worker do
  let!(:blog) { Blog.first || create(:blog) }
  let(:user) { create(:user) }

  before do
    allow(Rails.env).to receive(:production?).and_return(true)
  end

  def network_jobs
    RandomNetworkShareJob.jobs.map { |job| job['args'] }
  end

  describe '#perform' do
    it 'hands each network its own job, with the schedule’s arguments' do
      described_class.new.perform('Landscapes', %w[Bluesky Mastodon], 12, 'Cherry Blossoms')

      expect(network_jobs).to eq([
        ['Bluesky', ['Landscapes'], 12, ['Cherry Blossoms']],
        ['Mastodon', ['Landscapes'], 12, ['Cherry Blossoms']]
      ])
    end

    it 'runs each network at a random moment of its own in the next hour' do
      job = described_class.new
      allow(job).to receive(:rand).with(0..60).and_return(10, 50)

      freeze_time do
        job.perform([], %w[Bluesky Mastodon])

        expect(RandomNetworkShareJob.jobs.map { |enqueued| enqueued['at'] })
          .to match([be_within(1).of(10.minutes.from_now.to_f), be_within(1).of(50.minutes.from_now.to_f)])
      end
    end

    it 'runs them now if asked to share immediately' do
      described_class.new.perform('Great Gray Owls', %w[Bluesky Mastodon], 1, [], true)

      expect(network_jobs.map(&:first)).to eq(%w[Bluesky Mastodon])
      expect(RandomNetworkShareJob.jobs.map { |job| job['at'] }).to all(be_nil)
    end

    # One at a time, a failure or a shutdown partway through would leave only some enqueued.
    it 'enqueues all the networks in one push' do
      expect(RandomNetworkShareJob).to receive(:perform_bulk).once.and_call_original

      described_class.new.perform([], %w[Bluesky Mastodon Instagram Threads])

      expect(network_jobs.size).to eq(4)
    end

    # Its retries would enqueue every network again, including those the failed run had done.
    it "isn't retried" do
      expect(described_class.get_sidekiq_options['retry']).to be false
    end

    it 'skips a network it doesn’t know' do
      described_class.new.perform([], %w[Twitter Mastodon])

      expect(network_jobs.map(&:first)).to eq(['Mastodon'])
    end

    it 'does nothing outside production' do
      allow(Rails.env).to receive(:production?).and_return(false)
      described_class.new.perform([], ['Bluesky'])
      expect(network_jobs).to be_empty
    end

    it 'does nothing without networks' do
      described_class.new.perform([], [])
      expect(network_jobs).to be_empty
    end

    # A new photo was just published, and its own shares take precedence.
    it 'does nothing within an hour of a new entry' do
      create(:entry, :published, blog: blog, user: user, published_at: 30.minutes.ago)
      described_class.new.perform([], ['Bluesky'])
      expect(network_jobs).to be_empty
    end
  end
end
