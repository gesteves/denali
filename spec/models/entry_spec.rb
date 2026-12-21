require 'rails_helper'

RSpec.describe Entry, type: :model do
  let(:user) { create(:user) }
  let(:blog) { create(:blog) }

  describe 'associations' do
    it { should belong_to(:blog) }
    it { should belong_to(:user) }
    it { should have_many(:photos).dependent(:destroy) }
  end

  describe '#es_parks' do
    let(:entry) { create(:entry, :published, :with_photo, blog: blog, user: user, show_location: true) }

    before { entry.photos.first.update!(park: create(:park, code: 'yose', display_name: 'Yosemite National Park')) }

    it 'indexes the park' do
      expect(entry.reload.es_parks).to include('yose')
    end

    it 'leaves the park out when the entry hides its location' do
      entry.update!(show_location: false)
      expect(entry.reload.es_parks).to eq('')
    end
  end

  describe 'validations' do
    it { should validate_presence_of(:title) }
    it { should validate_inclusion_of(:status).in_array(Entry::STATUSES) }

    it 'should not save entry without title' do
      entry = Entry.new(body: 'Test', blog: blog, user: user)
      expect(entry.save).to be false
    end
  end

  describe '#update_tags' do
    # Three saves meant three rounds of search indexing and cache purges.
    it 'retags the entry in a single save' do
      entry = create(:entry, :published, :with_photo, blog: blog, user: user)
      entry.photos.first.update!(camera: create(:camera, make: 'Leica', display_name: 'Leica Q3'))
      entry = Entry.find(entry.id)

      expect(entry).to receive(:save!).once.and_call_original
      entry.update_tags

      expect(entry.reload.equipment_list).to include('Leica', 'Leica Q3')
    end

    # The photo jobs each rebuild tags from their own copy of the entry, and acts-as-taggable-on
    # writes the whole list a copy holds, so a copy that read the tags before another job added one
    # would delete it again.
    %i[update_tags update_equipment_tags update_location_tags update_style_tags].each do |rebuild|
      it "keeps a tag added since the copy was loaded (##{rebuild})" do
        entry = create(:entry, :published, :with_photo, blog: blog, user: user)
        stale = Entry.find(entry.id)
        stale.tag_list

        Entry.find(entry.id).add_tags('Landscapes')
        stale.public_send(rebuild)

        expect(entry.reload.tag_list).to include('Landscapes')
      end
    end

    it 'keeps a tag a stale copy added alongside a rebuild' do
      entry = create(:entry, :published, :with_photo, blog: blog, user: user)
      stale = Entry.find(entry.id)
      stale.tag_list

      Entry.find(entry.id).add_tags('Landscapes')
      stale.add_tags('Mountains')

      expect(entry.reload.tag_list).to include('Landscapes', 'Mountains')
    end
  end

  describe 'queue positions' do
    # The status has to change from nil on create for handle_status_change to run;
    # a column default would make it a no-op and leave drafts in the queue list.
    it 'gives a new draft no queue position' do
      expect(create(:entry, :draft, blog: blog, user: user).reload.position).to be_nil
    end

    it 'gives a new queued entry one' do
      expect(create(:entry, :queued, blog: blog, user: user).reload.position).to be_present
    end
  end

  describe 'before_save callbacks' do
    it 'should set slug before saving' do
      title = 'This should be in my title'
      entry = Entry.new(title: title, body: 'Whatever.', status: 'draft', blog: blog, user: user)
      entry.save
      expect(entry.slug).to eq('this-should-be-in-my-title')
    end

    it 'should set preview hash before saving' do
      entry = Entry.new(title: 'This is my title', body: 'Whatever.', status: 'draft', blog: blog, user: user)
      entry.save
      expect(entry.preview_hash).not_to be_nil
    end
  end

  describe 'status management' do
    context 'when draft' do
      it 'should be draft' do
        entry = create(:entry, :draft, blog: blog, user: user)
        expect(entry).to be_is_draft
        expect(FlickrJob.jobs.size).to eq(0)
        expect(WebhookJob.jobs.size).to eq(0)
      end
    end

    context 'when queued' do
      it 'should be queued' do
        entry = create(:entry, :queued, blog: blog, user: user)
        expect(entry).to be_is_queued
        expect(FlickrJob.jobs.size).to eq(0)
        expect(WebhookJob.jobs.size).to eq(0)
      end
    end

    context 'when published' do
      before do
        create_list(:webhook, 2, blog: blog)
      end

      it 'should be published' do
        entry = create(:entry, status: 'published', blog: blog, user: user, post_to_flickr: false)
        expect(entry).to be_is_published
        expect(FlickrJob.jobs.size).to eq(0)
        expect(WebhookJob.jobs.size).to eq(2)
      end
    end
  end

  describe 'status transitions' do
    before do
      create_list(:webhook, 2, blog: blog)
    end

    it 'should change drafts to published' do
      entry = create(:entry, :draft, blog: blog, user: user)
      entry.publish
      expect(entry).to be_is_published
    end

    it 'should change queued to published' do
      entry = create(:entry, :queued, blog: blog, user: user)
      entry.publish
      expect(entry).to be_is_published
    end

    it 'should change drafts to queued' do
      entry = create(:entry, :draft, blog: blog, user: user)
      entry.queue
      expect(entry).to be_is_queued
    end

    it 'should change queued to draft' do
      entry = create(:entry, :queued, blog: blog, user: user)
      entry.draft
      expect(entry).to be_is_draft
    end

    it 'should not change published to queued' do
      entry = create(:entry, :published, blog: blog, user: user)
      entry.queue
      expect(entry).to be_is_published
    end

    it 'should not change published to draft' do
      entry = create(:entry, :published, blog: blog, user: user)
      entry.draft
      expect(entry).to be_is_published
    end
  end

  describe 'published_at and modified_at timestamps' do
    before do
      create_list(:webhook, 2, blog: blog)
    end

    it 'publish should set published_at & modified_at' do
      entry = create(:entry, :queued, blog: blog, user: user)
      expect(entry.published_at).to be_nil
      expect(entry.modified_at).to be_nil
      entry.publish
      expect(entry.published_at).not_to be_nil
      expect(entry.modified_at).not_to be_nil
    end

    it 'draft should not set published_at' do
      entry = create(:entry, :queued, blog: blog, user: user)
      entry.draft
      expect(entry.published_at).to be_nil
    end

    it 'queue should not set published_at' do
      entry = create(:entry, :draft, blog: blog, user: user)
      entry.queue
      expect(entry.published_at).to be_nil
    end

    it 'published_at should not change on subsequent publishes' do
      entry = create(:entry, :queued, blog: blog, user: user)
      entry.publish
      published_at = entry.reload.published_at
      entry.publish
      expect(entry.reload.published_at).to eq(published_at)
    end
  end

  describe 'job enqueueing' do
    before do
      create_list(:webhook, 2, blog: blog)
    end

    it 'publish should enqueue webhook jobs' do
      entry = create(:entry, :queued, blog: blog, user: user, post_to_flickr: false)
      expect(FlickrJob.jobs.size).to eq(0)
      expect(WebhookJob.jobs.size).to eq(0)
      entry.publish
      expect(FlickrJob.jobs.size).to eq(0)
      expect(WebhookJob.jobs.size).to eq(2)
    end

    it 'changing drafts to queued should not enqueue jobs' do
      entry = create(:entry, :draft, blog: blog, user: user)
      entry.queue
      expect(FlickrJob.jobs.size).to eq(0)
      expect(WebhookJob.jobs.size).to eq(0)
    end

    it 'changing queued to draft should not enqueue jobs' do
      entry = create(:entry, :queued, blog: blog, user: user)
      entry.draft
      expect(FlickrJob.jobs.size).to eq(0)
      expect(WebhookJob.jobs.size).to eq(0)
    end
  end

  describe 'position management' do
    it 'queuing should set a position' do
      entry = create(:entry, :queued, blog: blog, user: user)
      expect(entry.position).not_to be_nil
    end

    it 'publishing a queued post should clear the position' do
      create_list(:webhook, 2, blog: blog)
      entry = create(:entry, :queued, blog: blog, user: user)
      expect(entry.position).not_to be_nil
      entry.publish
      expect(entry.position).to be_nil
    end

    it 'publish should not set position' do
      create_list(:webhook, 2, blog: blog)
      entry = create(:entry, :queued, blog: blog, user: user)
      entry.publish
      expect(entry.position).to be_nil
    end

    it 'draft should not set position' do
      entry = create(:entry, :queued, blog: blog, user: user)
      entry.draft
      expect(entry.position).to be_nil
    end

    it 'queue should set position' do
      entry = create(:entry, :draft, blog: blog, user: user)
      entry.queue
      expect(entry.position).not_to be_nil
    end

    it 'entry positioning should work' do
      # Clear any existing queued entries to ensure clean position state
      Entry.queued.destroy_all

      entry_1 = create(:entry, :queued, blog: blog, user: user, position: 1)
      entry_2 = create(:entry, :queued, blog: blog, user: user)
      entry_3 = create(:entry, :queued, blog: blog, user: user)

      entry_1.move_lower
      expect(entry_1.position).to eq(2)

      entry_1.move_higher
      expect(entry_1.position).to eq(1)

      entry_1.move_to_bottom
      expect(entry_1.position).to eq(3)

      entry_1.move_to_top
      expect(entry_1.position).to eq(1)
    end
  end

  describe 'formatting' do
    it 'entry formatting should work' do
      entry = Entry.new(
        title: "This is the *title* you're looking for & stuff",
        body: "This is the *body* you're looking for & stuff.",
        status: 'queued',
        blog: blog,
        user: user
      )
      entry.save
      # SmartyPants converts ' to ' (RIGHT SINGLE QUOTATION MARK U+2019)
      expect(entry.plain_title).to eq("This is the title you\u2019re looking for & stuff")
      expect(entry.formatted_body).to eq("<p>This is the <em>body</em> you&rsquo;re looking for &amp; stuff.</p>\n")
      expect(entry.plain_body).to eq("This is the body you\u2019re looking for & stuff.")
    end
  end

  describe 'hashtag selection' do
    let(:entry) { create(:entry, :published, blog: blog, user: user, tag_list: 'mountains') }

    before do
      # More matching hashtags than fit, so a different draw gives a different caption.
      12.times do |i|
        create(:tag_customization, blog: blog, tag_list: 'mountains',
               mastodon_hashtags: "#Tag#{i}A #Tag#{i}B", bluesky_hashtags: "#Sky#{i}A #Sky#{i}B")
      end
    end

    # CaptionValidityJob checks one caption and the share job builds another, so
    # they have to agree on which hashtags go in.
    it 'picks the same hashtags every time for the same entry' do
      draws = 5.times.map { Entry.find(entry.id).mastodon_hashtags }
      expect(draws.uniq.size).to eq(1)

      draws = 5.times.map { Entry.find(entry.id).bluesky_hashtags }
      expect(draws.uniq.size).to eq(1)
    end

    it 'still limits the number of hashtags' do
      expect(entry.mastodon_hashtags.split.size).to eq(5)
    end
  end

  describe '#bluesky_caption' do
    it 'turns square brackets in the title into parentheses' do
      # The caption wraps the title in a Markdown link, and MarkdownLinks can't cross a bracket,
      # so a title holding one would leave the raw "[...](...)" in the post.
      entry = Entry.new(title: 'Sunset [Redux]', body: 'Body', status: 'queued', blog: blog, user: user)
      entry.save

      caption = entry.bluesky_caption

      expect(caption).to start_with('[Sunset (Redux)](')
      expect(Bluesky.plain_text(caption)).to start_with('Sunset (Redux)')
      expect(Bluesky.render(caption).links).not_to be_empty
    end

    it 'produces a caption whose link covers the title' do
      entry = Entry.new(title: 'A Good Day', body: 'Body', status: 'queued', blog: blog, user: user)
      entry.save

      post = Bluesky.render(entry.bluesky_caption)

      expect(post.text).to start_with('A Good Day')
      expect(post.links.first.start).to eq(0)
      expect(post.links.first.finish).to eq('A Good Day'.length)
    end
  end

  describe 'tag customizations' do
    describe 'flickr_groups' do
      it 'returns groups when all tags match' do
        # Create tag customization without default tags, only with 'tag c' and 'tag d'
        tag_customization = TagCustomization.new(flickr_groups: 'https://flickr.com/whatever/', blog: blog)
        tag_customization.tag_list.add('tag c', 'tag d')
        tag_customization.save!

        entry = create(:entry, :queued, blog: blog, user: user)
        expect(entry.flickr_groups).to be_empty

        entry.add_tags('tag c')
        entry.reload
        expect(entry.flickr_groups).to be_empty

        entry.add_tags('tag d')
        entry.reload
        expect(entry.flickr_groups).not_to be_empty
      end
    end

    describe 'flickr_albums' do
      it 'returns albums when all tags match' do
        # Create tag customization without default tags, only with 'tag c' and 'tag d'
        tag_customization = TagCustomization.new(flickr_albums: 'https://flickr.com/whatever/', blog: blog)
        tag_customization.tag_list.add('tag c', 'tag d')
        tag_customization.save!

        entry = create(:entry, :queued, blog: blog, user: user)
        expect(entry.flickr_albums).to be_empty

        entry.add_tags('tag c')
        entry.reload
        expect(entry.flickr_albums).to be_empty

        entry.add_tags('tag d')
        entry.reload
        expect(entry.flickr_albums).not_to be_empty
      end
    end
  end

  describe 'adding tags' do
    it 'should properly categorize tags' do
      entry = create(:entry, :queued, blog: blog, user: user)
      entry.tag_list = 'Panda'
      entry.location_list = 'Washington'
      entry.equipment_list = 'Nikon'
      entry.style_list = 'Black & White'
      entry.save!
      entry.reload

      entry.add_tags('Panda, Washington, Mammal')
      expect(entry.tag_list).to include('Panda')
      expect(entry.location_list).to include('Washington')
      expect(entry.style_list).to include('Black & White')

      expect(entry.tag_list).to include('Mammal')
      expect(entry.tag_list).not_to include('Washington')
    end
  end

  describe '.find_by_url' do
    before do
      create_list(:webhook, 2, blog: blog)
    end

    it 'returns the correct entry for a valid url' do
      entry = create(:entry, :published, blog: blog, user: user)
      found_entry = Entry.find_by_url(url: entry.permalink_url)
      expect(found_entry).to eq(entry)
    end

    it 'raises RecordNotFound for invalid urls' do
      expect { Entry.find_by_url(url: 'foo') }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  # Stubbed at the HTTP level, so the response goes through the real client and
  # its JSON parsing. An upgrade to the json gem once broke that parsing, and
  # since #related rescues everything, every entry page quietly lost the section.
  describe '#related' do
    let(:entry) { create(:entry, :published, blog: blog, user: user) }
    let(:first_match) { create(:entry, :published, blog: blog, user: user) }
    let(:second_match) { create(:entry, :published, blog: blog, user: user) }

    def stub_search(body, status: 200)
      stub_request(:post, %r{/#{Entry.index_name}/_search}).to_return(
        status: status,
        body: body.to_json,
        headers: { 'Content-Type' => 'application/json', 'X-Elastic-Product' => 'Elasticsearch' }
      )
    end

    it 'returns nil when the search fails, or raises when asked to' do
      stub_search({ error: 'boom' }, status: 503)

      expect(entry.related).to be_nil
      expect { entry.related(raise_on_error: true) }.to raise_error(Entry::RelatedEntriesUnavailable)
    end

    it 'returns the matching entries in the order Elasticsearch ranked them' do
      stub_search({
        hits: {
          total: { value: 2, relation: 'eq' },
          hits: [
            { _index: Entry.index_name, _id: second_match.id.to_s, _score: 2.0 },
            { _index: Entry.index_name, _id: first_match.id.to_s, _score: 1.0 }
          ]
        }
      })

      expect(entry.related).to eq([second_match, first_match])
    end

    it 'returns nil when the search fails' do
      stub_search({ error: { type: 'search_phase_execution_exception' } }, status: 500)

      expect(entry.related).to be_nil
    end
  end

  describe '.eligible_for_random_share' do
    let!(:shareable_entry) do
      create(:entry, :published, :with_photo, blog: blog, user: user,
             published_at: 2.years.ago,
             post_to_bluesky: true,
             post_to_mastodon: true,
             post_to_instagram: true,
             post_to_threads: true,
             last_shared_on_bluesky_at: 2.years.ago,
             last_shared_on_mastodon_at: 2.years.ago,
             last_shared_on_instagram_at: 2.years.ago,
             last_shared_on_threads_at: 2.years.ago,
             bluesky_shares_count: 0,
             mastodon_shares_count: 0,
             instagram_shares_count: 0,
             threads_shares_count: 0)
    end

    it 'returns published entries shareable on Bluesky' do
      results = Entry.eligible_for_random_share(platform: 'Bluesky')
      expect(results).to include(shareable_entry)
    end

    it 'returns published entries shareable on Mastodon' do
      results = Entry.eligible_for_random_share(platform: 'Mastodon')
      expect(results).to include(shareable_entry)
    end

    it 'returns published entries shareable on Instagram' do
      results = Entry.eligible_for_random_share(platform: 'Instagram')
      expect(results).to include(shareable_entry)
    end

    it 'returns published entries shareable on Threads' do
      results = Entry.eligible_for_random_share(platform: 'Threads')
      expect(results).to include(shareable_entry)
    end

    it 'excludes entries shared within not_shared_in period' do
      shareable_entry.update!(last_shared_on_bluesky_at: 2.months.ago)
      results = Entry.eligible_for_random_share(platform: 'Bluesky', not_shared_in: 1.month)
      expect(results).to include(shareable_entry)

      shareable_entry.update!(last_shared_on_bluesky_at: 1.day.ago)
      results = Entry.eligible_for_random_share(platform: 'Bluesky', not_shared_in: 1.month)
      expect(results).not_to include(shareable_entry)
    end

    it 'filters by tags when provided' do
      shareable_entry.tag_list = 'Landscapes'
      shareable_entry.save!

      results = Entry.eligible_for_random_share(platform: 'Bluesky', tags: ['Landscapes'])
      expect(results).to include(shareable_entry)

      results = Entry.eligible_for_random_share(platform: 'Bluesky', tags: ['Wildlife'])
      expect(results).not_to include(shareable_entry)
    end

    it 'excludes entries with excluded tags' do
      shareable_entry.tag_list = 'Cherry Blossoms'
      shareable_entry.save!

      results = Entry.eligible_for_random_share(platform: 'Bluesky', excluded_tags: ['Cherry Blossoms'])
      expect(results).not_to include(shareable_entry)
    end

    it 'returns nothing for an unknown platform' do
      results = Entry.eligible_for_random_share(platform: 'Twitter')
      expect(results).to be_empty
    end

    # ⚠️ An entry a share can't post is never recorded as shared, so it would stay among the least
    # shared forever, until it was all that was left to pick.
    it 'leaves out entries with no photos' do
      text_only = create(:entry, :published, blog: blog, user: user, published_at: 2.years.ago)

      expect(Entry.eligible_for_random_share(platform: 'Bluesky')).not_to include(text_only)
    end

    it "leaves out an entry whose caption is too long for the platform, on that platform only" do
      shareable_entry.update_columns(valid_threads_caption: false)

      expect(Entry.eligible_for_random_share(platform: 'Threads')).not_to include(shareable_entry)
      expect(Entry.eligible_for_random_share(platform: 'Mastodon')).to include(shareable_entry)
    end

    it 'picks the least shared among the entries it can actually post' do
      shareable_entry.update_columns(bluesky_shares_count: 3)
      never_shared_text_only = create(:entry, :published, blog: blog, user: user, published_at: 2.years.ago)

      results = Entry.eligible_for_random_share(platform: 'Bluesky')

      expect(results).to include(shareable_entry)
      expect(results).not_to include(never_shared_text_only)
    end
  end

  # Processing a new photo saves it, and so touches its entry, several times in a minute or two.
  describe 'background work after a burst of saves' do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    it 'reindexes the entry and checks its captions once' do
      entry = create(:entry, :published, :with_photo, blog: blog, user: user)
      photo = entry.photos.first
      # Setting them up opened windows of their own.
      Sidekiq::Job.clear_all
      Rails.cache.clear

      3.times { |i| photo.update!(location: "Place #{i}") }

      expect(ElasticsearchJob.jobs.map { |job| job['args'] }).to eq([[entry.id, 'update']])
      expect(CaptionValidityJob.jobs.map { |job| job['args'] }).to eq([[entry.id]])
    end
  end

  # The admin's entry cards subscribe to their entry's stream and refresh as it changes.
  describe 'admin page refreshes' do
    let!(:entry) { create(:entry, :draft, :with_photo, blog: blog, user: user) }

    before { allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to) }

    it 'broadcasts a refresh when the entry is updated' do
      entry.update!(title: 'A new title')

      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(entry, any_args)
    end

    # The photo jobs save the photo, which reaches the entry only as a touch.
    it 'broadcasts a refresh when one of its photos is saved' do
      entry.photos.first.update!(location: 'Somewhere')

      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(entry, any_args)
    end

    # The list pages have no card, and so no subscription, for an entry that's new to them.
    describe "the blog's list pages" do
      let(:list_stream) { Entry.list_stream_for(blog) }

      it 'refresh when an entry is created' do
        create(:entry, :queued, blog: blog, user: user)

        expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(*list_stream, any_args)
      end

      it 'refresh when an entry changes status' do
        Entry.find(entry.id).queue

        expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(*list_stream, any_args).at_least(:once)
      end

      # The queued and published pages both. A queued entry is published from its own
      # after_commit, which skips every callback declared after it.
      it 'refresh when a queued entry is published' do
        queued = create(:entry, :queued, blog: blog, user: user)
        # Set after the create, which broadcasts too, so only the publish counts.
        expect(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to).with(*list_stream, any_args).at_least(:once)
        expect(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to).with(queued, any_args).at_least(:once)

        Entry.find(queued.id).publish
      end

      # Their publish dates move up with them, and their cards are cached on their updated_at.
      it 'expire the cards of the entries behind one that leaves the queue' do
        first = create(:entry, :queued, blog: blog, user: user)
        second = create(:entry, :queued, blog: blog, user: user)
        second.update_columns(updated_at: 1.day.ago)

        Entry.find(first.id).publish

        expect(second.reload).to have_attributes(position: 1)
        expect(second.updated_at).to be > 1.minute.ago
      end

      it 'refresh when an entry is deleted' do
        Entry.find(entry.id).destroy

        expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(*list_stream, any_args)
      end

      it 'are left alone when an entry only changes what its card shows' do
        Entry.find(entry.id).update!(title: 'A new title')

        expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_later_to).with(*list_stream, any_args)
      end
    end
  end

  describe 'captions' do
    let(:entry) { create(:entry, :published, :with_photo, blog: blog, user: user) }

    # Each hashtag and topic lookup matches the entry's tags against every tag customization. With
    # the tags loaded up front that happens in memory, so the queries don't grow with them.
    it "builds every network's caption without a query per tag customization" do
      entry.update!(tag_list: 'Landscapes, Wildlife')
      count_queries = lambda do
        loaded = Entry.with_share_includes.find(entry.id)
        queries = 0
        counter = ->(*, payload) { queries += 1 unless payload[:name] == 'SCHEMA' || payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') do
          Entry::SHARE_NETWORKS.each { |network| loaded.caption_for(network) }
          loaded.instagram_hashtags
          loaded.threads_topic
        end
        queries
      end

      2.times { |i| create(:tag_customization, blog: blog, tag_list: "Tag #{i}", bluesky_hashtags: '#a', threads_topics: 'Topic') }
      with_two = count_queries.call
      6.times { |i| create(:tag_customization, blog: blog, tag_list: "More #{i}", bluesky_hashtags: '#b', threads_topics: 'Topic') }

      expect(count_queries.call).to eq(with_two)
    end

    # Tracking parameters made every network's link different and longer, and the stored validity
    # flags were measured without them.
    it 'link to the entry without tracking parameters' do
      %w[Bluesky Mastodon Threads].each do |network|
        expect(entry.caption_for(network)).to include(entry.permalink_url)
        expect(entry.caption_for(network)).not_to include('utm_')
      end
    end

    describe '#valid_caption_for?' do
      it 'holds a caption within the limit' do
        Entry::SHARE_NETWORKS.each { |network| expect(entry.valid_caption_for?(network)).to be true }
      end

      it 'refuses one over the limit' do
        entry.update!(threads_text: 'x' * 500, instagram_text: 'x' * 2200, mastodon_text: 'x' * 500, bluesky_text: 'x' * 300)

        Entry::SHARE_NETWORKS.each { |network| expect(entry.valid_caption_for?(network)).to be false }
      end

      it 'refuses an unknown network' do
        expect { entry.valid_caption_for?('Twitter') }.to raise_error(ArgumentError)
      end
    end

    describe '#update_caption_validity' do
      it 'records each network’s check' do
        entry.update_columns(threads_text: 'x' * 500, valid_threads_caption: true, valid_mastodon_caption: false)

        entry.reload.update_caption_validity

        expect(entry.reload).to have_attributes(valid_threads_caption: false, valid_mastodon_caption: true)
      end

      # The admin's cards and list pages are cached on the entry and the blog.
      it 'expires the admin’s cached cards and refreshes its pages' do
        entry.update_columns(updated_at: 1.day.ago)
        allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to)
        blog.update_columns(updated_at: 1.day.ago)

        entry.reload.update_caption_validity

        expect(entry.reload.updated_at).to be > 1.minute.ago
        expect(blog.reload.updated_at).to be > 1.minute.ago
        expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(entry, any_args)
      end
    end
  end

  describe 'territories' do
    let(:territory1) { create(:territory, name: 'Shoshone-Bannock') }
    let(:territory2) { create(:territory, name: 'Eastern Shoshone') }
    let(:territory3) { create(:territory, name: 'Cheyenne') }

    it 'returns nil when show_location is false' do
      entry = create(:entry, blog: blog, user: user, show_location: false)
      photo = create(:photo, entry: entry)
      create(:photo_territory, photo: photo, territory: territory1)

      expect(entry.territories).to be_nil
      expect(entry.territory_list).to be_nil
    end

    it 'returns empty when no territories' do
      entry = create(:entry, blog: blog, user: user, show_location: true)
      create(:photo, entry: entry)

      expect(entry.territories).to be_empty
      expect(entry.territory_list).to be_nil
    end

    it 'formats single territory correctly' do
      entry = create(:entry, blog: blog, user: user, show_location: true)
      photo = create(:photo, entry: entry)
      create(:photo_territory, photo: photo, territory: territory1)
      entry.reload

      expect(entry.territory_list).to eq('Shoshone-Bannock')
    end

    it 'formats two territories correctly' do
      entry = create(:entry, blog: blog, user: user, show_location: true)
      photo = create(:photo, entry: entry)
      create(:photo_territory, photo: photo, territory: territory1)
      create(:photo_territory, photo: photo, territory: territory2)
      entry.reload

      expect(entry.territory_list).to eq('Shoshone-Bannock and Eastern Shoshone')
    end

    it 'formats three territories correctly' do
      entry = create(:entry, blog: blog, user: user, show_location: true)
      photo = create(:photo, entry: entry)
      create(:photo_territory, photo: photo, territory: territory1)
      create(:photo_territory, photo: photo, territory: territory2)
      create(:photo_territory, photo: photo, territory: territory3)
      entry.reload

      expect(entry.territory_list).to eq('Shoshone-Bannock, Eastern Shoshone, and Cheyenne')
    end
  end

  describe 'cache purging' do
    describe '#cache_tags' do
      it 'includes the shared tag for a published entry, which appears in lists' do
        entry = create(:entry, :published, blog: blog, user: user)
        expect(entry.cache_tags).to contain_exactly(CacheTags.entry(entry.id), CacheTags::ENTRIES)
      end

      it 'omits the shared tag for a draft, which appears in no list' do
        entry = create(:entry, blog: blog, user: user)
        expect(entry.cache_tags).to eq([CacheTags.entry(entry.id)])
      end

    end

    it 'purges immediately on publish, so the post appears without waiting' do
      entry = create(:entry, blog: blog, user: user)

      expect(CachePurgeJob).to receive(:perform_async).with(CacheTags.entry(entry.id), CacheTags::ENTRIES)

      entry.update(status: 'published')
    end

    it 'purges the lists on unpublish, even though the entry has left them' do
      entry = create(:entry, :published, blog: blog, user: user)

      expect(CachePurgeJob).to receive(:perform_async).with(CacheTags.entry(entry.id), CacheTags::ENTRIES)

      entry.update(status: 'draft')
    end

    it 'purges on update' do
      entry = create(:entry, :published, blog: blog, user: user)

      expect(CachePurgeJob).to receive(:enqueue).with(CacheTags.entry(entry.id), CacheTags::ENTRIES)

      entry.update(title: 'A new title')
    end

    it 'purges on destroy' do
      entry = create(:entry, :published, blog: blog, user: user)

      expect(CachePurgeJob).to receive(:enqueue).with(CacheTags.entry(entry.id), CacheTags::ENTRIES)

      entry.destroy
    end

    it 'does not invalidate the whole site when a draft is edited' do
      entry = create(:entry, blog: blog, user: user)

      expect(CachePurgeJob).to receive(:enqueue).with(CacheTags.entry(entry.id))

      entry.update(title: 'Still a draft')
    end

    it 'does not invalidate the whole site during the job storm after an upload' do
      entry = create(:entry, blog: blog, user: user)
      photo = create(:photo, entry: entry)

      expect(CachePurgeJob).to receive(:enqueue).with(CacheTags.entry(entry.id)).at_least(:once)
      expect(CachePurgeJob).not_to receive(:enqueue).with(anything, CacheTags::ENTRIES)

      # Stands in for PhotoExifJob and friends, each of which saves a photo and
      # touches its entry. The touch leaves the entry's saved_changes stale, so
      # this would regress if cache_tags went back to dirty tracking.
      photo.update(alt_text: 'A mountain')
    end
  end

  describe 'standard.site' do
    let(:blog) { create(:blog, :on_standard_site) }
    let(:user) { create(:user) }

    def standard_site_args
      StandardSiteJob.jobs.map { |job| job['args'] }
    end

    it 'queues a sync when an entry is published' do
      entry = create(:entry, blog: blog, user: user)
      StandardSiteJob.jobs.clear

      entry.publish

      expect(standard_site_args).to include(['sync_document', entry.id])
    end

    # ⚠️ The hourly publish takes entries from the queue, and a queued entry has a list position.
    # Taking it out of the list is a save of its own inside the status change's after_commit, and
    # that nested commit leaves the publish's later update callbacks skipped.
    it 'queues a sync when a queued entry is published' do
      entry = create(:entry, :queued, blog: blog, user: user)
      StandardSiteJob.jobs.clear

      entry.publish

      expect(standard_site_args).to include(['sync_document', entry.id])
    end

    # ⚠️ The point of the whole feature: flipping the setting has to publish or unpublish the
    # record right away, not wait for a backfill. sync_document decides which from the reloaded
    # row, so one operation covers both directions.
    it 'queues a sync when the search-engine setting changes, either way' do
      entry = create(:entry, :published, blog: blog, user: user)

      StandardSiteJob.jobs.clear
      entry.update!(hide_from_search_engines: true)
      expect(standard_site_args).to include(['sync_document', entry.id])

      StandardSiteJob.jobs.clear
      entry.update!(hide_from_search_engines: false)
      expect(standard_site_args).to include(['sync_document', entry.id])
    end

    it 'queues a delete when an entry is destroyed' do
      entry = create(:entry, :published, blog: blog, user: user)
      id = entry.id
      StandardSiteJob.jobs.clear

      entry.destroy

      expect(standard_site_args).to include(['delete_document', id])
    end

    # The photo jobs touch an entry row for reasons no reader would call an edit.
    it 'queues nothing for a save that changes nothing the record carries' do
      entry = create(:entry, :published, blog: blog, user: user)
      StandardSiteJob.jobs.clear

      entry.update!(bluesky_text: 'A different caption')

      expect(StandardSiteJob.jobs).to be_empty
    end

    it 'queues nothing for a blog that names no account' do
      plain = create(:blog)
      StandardSiteJob.jobs.clear

      create(:entry, :published, blog: plain, user: user)

      expect(StandardSiteJob.jobs).to be_empty
    end

    # A draft or queued entry never had a record, so there's nothing for a sync to do.
    it 'queues nothing for a new entry that isn’t published' do
      StandardSiteJob.jobs.clear

      create(:entry, :draft, blog: blog, user: user)
      create(:entry, :queued, blog: blog, user: user)

      expect(StandardSiteJob.jobs).to be_empty
    end

    it 'queues nothing for an edit to a draft' do
      entry = create(:entry, :draft, blog: blog, user: user)
      StandardSiteJob.jobs.clear

      entry.update!(title: 'A different title')

      expect(StandardSiteJob.jobs).to be_empty
    end

    # The record has to go when the entry stops being published, however that happens.
    it 'queues a sync when a published entry stops being published' do
      entry = create(:entry, :published, blog: blog, user: user)
      StandardSiteJob.jobs.clear

      entry.update!(status: 'draft')

      expect(standard_site_args).to include(['sync_document', entry.id])
    end

    # ⚠️ STANDARD_SITE_FIELDS are columns on entries and tags live in taggings, so the after_commit
    # never sees a tag change. Without these enqueues a camera rename, a bulk tag edit, or the
    # update_tags that follows an entry form save would leave the record's tags as they were.
    it 'queues a sync when the auto-generated tags are rebuilt' do
      entry = create(:entry, :published, blog: blog, user: user)
      StandardSiteJob.jobs.clear

      entry.update_tags

      expect(standard_site_args).to include(['sync_document', entry.id])
    end

    it 'queues a sync when tags are added' do
      entry = create(:entry, :published, blog: blog, user: user)
      StandardSiteJob.jobs.clear

      entry.add_tags('Landscapes')

      expect(standard_site_args).to include(['sync_document', entry.id])
    end

    it 'queues nothing for a tag change on a blog that names no account' do
      plain = create(:blog)
      entry = create(:entry, :published, blog: plain, user: user)
      StandardSiteJob.jobs.clear

      entry.add_tags('Landscapes')

      expect(StandardSiteJob.jobs).to be_empty
    end
  end

  describe '#publish' do
    let(:blog) { create(:blog) }
    let(:user) { create(:user) }

    # PublishJob and the admin's button can both reach the same queued entry.
    it "doesn't send the shares again when the entry was published in the meantime" do
      entry = create(:entry, :queued, blog: blog, user: user)
      stale = Entry.find(entry.id)
      entry.publish

      expect(stale).not_to receive(:enqueue_publish_jobs)
      expect(stale.publish).to be true
      expect(stale).to be_is_published
    end

    it 'publishes a new entry that has not been saved yet' do
      entry = build(:entry, blog: blog, user: user, status: 'draft')

      expect(entry.publish).to be true
      expect(entry.reload).to be_is_published
    end
  end

  describe 'shares of a newly published entry' do
    let(:blog) { create(:blog) }
    let(:user) { create(:user) }

    before { Sidekiq::Job.clear_all }

    it 'go out at once when the photos were uploaded a while ago' do
      entry = create(:entry, :queued, :with_photo, blog: blog, user: user, post_to_mastodon: true, post_to_bluesky: true, post_to_flickr: true)
      entry.photos.update_all(created_at: 1.hour.ago)
      Sidekiq::Job.clear_all

      entry.reload.publish

      expect(MastodonJob.jobs.first['at']).to be_nil
      expect(BlueskyJob.jobs.first['at']).to be_nil
      expect(FlickrJob.jobs.first['at']).to be_nil
    end

    # The photo jobs are still filling in the camera, place and tags the captions use.
    it 'wait for the photo jobs when the photos were only just uploaded' do
      entry = create(:entry, :queued, :with_photo, blog: blog, user: user, post_to_mastodon: true, post_to_bluesky: true, post_to_flickr: true)
      Sidekiq::Job.clear_all

      freeze_time do
        entry.reload.publish

        expected = Entry::PHOTO_PROCESSING_TIME.from_now.to_f
        expect(MastodonJob.jobs.first['at']).to be_within(1).of(expected)
        expect(BlueskyJob.jobs.first['at']).to be_within(1).of(expected)
        expect(FlickrJob.jobs.first['at']).to be_within(1).of(expected)
      end
    end
  end

  describe 'Mastodon caption length' do
    let(:entry) { create(:entry, :published, :with_photo, blog: create(:blog), user: create(:user)) }

    # Mastodon counts every link as 23 characters.
    it 'counts links the way Mastodon does' do
      link = "https://example.com/#{'a' * 400}"
      entry.update!(mastodon_text: "#{'x' * 200} #{link}")

      expect(entry.mastodon_caption.length).to be > 500
      expect(entry.valid_caption_for?('Mastodon')).to be true
    end
  end
end
