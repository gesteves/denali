require 'rails_helper'

RSpec.describe RecheckCaptionValidityJob, type: :worker do
  let(:blog) { create(:blog) }
  let(:user) { create(:user) }

  before { Sidekiq::Job.clear_all }

  it "queues a check for each of the blog's photo entries" do
    with_photo = create(:entry, :published, :with_photo, blog: blog, user: user)
    create(:entry, :published, blog: blog, user: user)
    create(:entry, :published, :with_photo, blog: create(:blog), user: user)
    CaptionValidityJob.clear

    described_class.new.perform(blog.id)

    expect(CaptionValidityJob.jobs.map { |job| job['args'] }).to eq([[with_photo.id]])
  end

  # Their hashtags are part of every matching entry's captions.
  it 'is queued when a tag customization changes' do
    customization = create(:tag_customization, blog: blog)
    described_class.clear

    customization.update!(mastodon_hashtags: '#one #two')

    expect(described_class.jobs.map { |job| job['args'] }).to eq([[blog.id]])
  end
end
