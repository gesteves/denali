require 'rails_helper'

RSpec.describe "GraphQL", type: :request do
  let!(:blog) { Blog.first || create(:blog) }
  let(:user) { create(:user) }

  def execute_query(query, variables: {}, auth_token: nil)
    headers = { 'Content-Type' => 'application/json' }
    headers['Authorization'] = "Bearer #{auth_token}" if auth_token

    post graphql_path, params: { query: query, variables: variables }.to_json, headers: headers
    JSON.parse(response.body)
  end

  describe "POST /graphql" do
    describe "blog query" do
      it "returns blog information" do
        query = <<~GRAPHQL
          query {
            blog {
              id
              name
              about
              tagLine
              postsPerPage
              showRelatedEntries
              timeZone
            }
          }
        GRAPHQL

        result = execute_query(query)

        expect(response).to have_http_status(:success)
        expect(result['data']['blog']).to include(
          'name' => blog.name,
          'about' => blog.about,
          'postsPerPage' => blog.posts_per_page
        )
      end

      it "returns blog with entries" do
        entries = create_list(:entry, 3, :published, :with_photo, blog: blog, user: user)
        entries.each { |e| e.photos.each { |p| attach_image_to_photo(p) } }

        query = <<~GRAPHQL
          query {
            blog {
              id
              name
              entries(page: 1, count: 10) {
                entries {
                  id
                  title
                  status
                }
                totalCount
                page
                totalPages
                hasNextPage
              }
            }
          }
        GRAPHQL

        result = execute_query(query)

        expect(response).to have_http_status(:success)
        entries_data = result['data']['blog']['entries']
        expect(entries_data['entries'].length).to eq(3)
        expect(entries_data['totalCount']).to eq(3)
        expect(entries_data['page']).to eq(1)
        expect(entries_data['hasNextPage']).to eq(false)
      end

      it "limits entries count to maximum of 100" do
        create_list(:entry, 5, :published, :with_photo, blog: blog, user: user).each do |e|
          e.photos.each { |p| attach_image_to_photo(p) }
        end

        query = <<~GRAPHQL
          query {
            blog {
              entries(count: 200) {
                entries {
                  id
                }
              }
            }
          }
        GRAPHQL

        result = execute_query(query)

        expect(response).to have_http_status(:success)
        # Should not error, count is capped at 100
        expect(result['errors']).to be_nil
      end
    end

    describe "entry query" do
      let!(:entry) do
        e = create(:entry, :published, :with_photo, blog: blog, user: user)
        e.photos.each { |p| attach_image_to_photo(p) }
        e
      end

      it "returns entry by URL" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              id
              title
              body
              formattedBody
              plainBody
              plainTitle
              status
              slug
              url
              photosCount
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(response).to have_http_status(:success)
        expect(result['data']['entry']).to include(
          'title' => entry.title,
          'slug' => entry.slug,
          'status' => 'published',
          'photosCount' => entry.photos_count
        )
      end

      it "returns entry with photos" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              id
              title
              photos {
                id
                altText
                width
                height
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(response).to have_http_status(:success)
        expect(result['data']['entry']['photos'].length).to eq(entry.photos.count)
      end

      it "returns entry with tags" do
        entry.tag_list = 'nature, landscape'
        entry.save!

        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              id
              tags {
                name
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(response).to have_http_status(:success)
        tag_names = result['data']['entry']['tags'].map { |t| t['name'] }
        expect(tag_names).to include('nature', 'landscape')
      end

      it "returns entry with user" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              id
              user {
                id
                name
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(response).to have_http_status(:success)
        expect(result['data']['entry']['user']['name']).to eq(user.name)
      end

      it "returns error for non-existent entry" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              id
              title
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: 'https://example.com/nonexistent' })

        expect(response).to have_http_status(:success)
        expect(result['errors']).to be_present
        expect(result['errors'].first['message']).to include("Can't find entry")
      end
    end

    describe "entries query" do
      before do
        create_list(:entry, 5, :published, :with_photo, blog: blog, user: user).each do |e|
          e.photos.each { |p| attach_image_to_photo(p) }
        end
      end

      it "returns paginated entries with metadata" do
        query = <<~GRAPHQL
          query {
            entries(page: 1, count: 3) {
              entries {
                id
                title
                status
              }
              totalCount
              page
              totalPages
              hasNextPage
            }
          }
        GRAPHQL

        result = execute_query(query)

        expect(response).to have_http_status(:success)
        page_data = result['data']['entries']
        expect(page_data['entries'].length).to eq(3)
        expect(page_data['totalCount']).to eq(5)
        expect(page_data['page']).to eq(1)
        expect(page_data['totalPages']).to eq(2)
        expect(page_data['hasNextPage']).to eq(true)
      end

      it "returns second page of entries" do
        query = <<~GRAPHQL
          query {
            entries(page: 2, count: 3) {
              entries {
                id
                title
              }
              hasNextPage
            }
          }
        GRAPHQL

        result = execute_query(query)

        expect(response).to have_http_status(:success)
        page_data = result['data']['entries']
        expect(page_data['entries'].length).to eq(2)
        expect(page_data['hasNextPage']).to eq(false)
      end

      it "limits count to maximum of 100" do
        query = <<~GRAPHQL
          query {
            entries(count: 150) {
              entries {
                id
              }
            }
          }
        GRAPHQL

        result = execute_query(query)

        expect(response).to have_http_status(:success)
        expect(result['errors']).to be_nil
      end

      it "clamps zero and negative pagination arguments" do
        create(:entry, :published, blog: blog, user: user)
        query = <<~GRAPHQL
          query {
            entries(page: -3, count: 0) {
              page
              entries { id }
            }
          }
        GRAPHQL

        result = execute_query(query)

        expect(result['errors']).to be_nil
        expect(result['data']['entries']['page']).to eq(1)
        expect(result['data']['entries']['entries'].length).to eq(1)
      end
    end

    describe "related entries" do
      let!(:entry) { create(:entry, :published, blog: blog, user: user) }
      let(:related_entry) { create(:entry, :published, blog: blog, user: user) }

      before do
        allow_any_instance_of(Entry).to receive(:related) { [Entry.find(related_entry.id)] }
      end

      it "returns related entries" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) { related { id } }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(result['errors']).to be_nil
        expect(result['data']['entry']['related']).to eq([{ 'id' => related_entry.id.to_s }])
      end

      it "refuses to nest related inside related, even through an alias" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) { related { id more: related { id } } }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(result['errors'].map { |e| e['message'] }).to include("Related entries can't be nested")
      end

      it "caps the number of related lookups per request" do
        aliases = (1..(Types::EntryType::MAX_RELATED_LOOKUPS + 1)).map { |i| "r#{i}: related { id }" }.join(' ')
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) { #{aliases} }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(result['errors'].map { |e| e['message'] }).to include("Too many related entry lookups")
      end
    end

    describe "entry page limits" do
      let!(:entry) { create(:entry, :published, blog: blog, user: user) }

      it "refuses to list a blog's entries from inside an entry" do
        result = execute_query('query { entries { entries { blog { entries { entries { id } } } } } }')

        expect(result['errors'].map { |e| e['message'] }).to include("Entries can't be nested inside an entry")
      end

      it "still returns an entry's blog, and a blog's entries next to it" do
        result = execute_query('query { entries { entries { blog { name } } } blog { entries { totalCount } } }')

        expect(result['errors']).to be_nil
        expect(result['data']['entries']['entries'].first['blog']['name']).to eq(blog.name)
        expect(result['data']['blog']['entries']['totalCount']).to eq(1)
      end

      it "caps the number of entry pages per request" do
        aliases = (1..(Types::BaseObject::MAX_ENTRY_PAGES + 1)).map { |i| "e#{i}: entries { totalCount }" }.join(' ')

        result = execute_query("query { #{aliases} }")

        expect(result['errors'].map { |e| e['message'] }).to include("Too many pages of entries")
      end

      it "refuses oversized queries" do
        result = execute_query("query { blog { #{'name ' * 6_000} } }")

        expect(result['data']).to be_nil
        expect(result['errors']).to be_present
      end
    end

    describe "search query" do
      it "refuses pages past what Elasticsearch can return" do
        expect(Entry).not_to receive(:published_search)
        result = execute_query('query { search(term: "x", page: 101, count: 100) { totalCount } }')
        expect(result['errors'].first['message']).to include("can't go past")
      end

      before do
        # Create entries with searchable content
        create(:entry, :published, :with_photo, title: "Mountain Photography", blog: blog, user: user).tap do |e|
          e.photos.each { |p| attach_image_to_photo(p) }
        end
        create(:entry, :published, :with_photo, title: "Ocean Waves", blog: blog, user: user).tap do |e|
          e.photos.each { |p| attach_image_to_photo(p) }
        end

        # Refresh Elasticsearch index if available
        if Entry.respond_to?(:__elasticsearch__)
          Entry.__elasticsearch__.refresh_index! rescue nil
        end
      end

      it "returns search results with pagination metadata", :vcr do
        # Stub Elasticsearch search when not available (e.g., in CI)
        mock_results = double(
          results: double(total: 0),
          records: Entry.none
        )
        allow(Entry).to receive(:published_search).and_return(mock_results)

        query = <<~GRAPHQL
          query($term: String!) {
            search(term: $term, page: 1, count: 10) {
              entries {
                id
                title
              }
              totalCount
              page
              totalPages
              hasNextPage
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { term: 'Mountain' })

        expect(response).to have_http_status(:success)
        page_data = result['data']['search']
        expect(page_data['entries']).to be_an(Array)
        expect(page_data['totalCount']).to be_a(Integer)
        expect(page_data['page']).to eq(1)
      end
    end

    describe "photo fields" do
      let!(:entry) do
        e = create(:entry, :published, :with_photo, blog: blog, user: user, show_location: true)
        e.photos.each do |p|
          attach_image_to_photo(p)
          p.update(latitude: 47.6062, longitude: -122.3321)
        end
        e
      end

      it "returns photo URLs with specified widths" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              photos {
                urls(widths: [640, 1280])
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(response).to have_http_status(:success)
        urls = result['data']['entry']['photos'].first['urls']
        expect(urls.length).to eq(2)
      end

      it "returns photo thumbnail URLs" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              photos {
                thumbnailUrls(widths: [320, 640])
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(response).to have_http_status(:success)
        urls = result['data']['entry']['photos'].first['thumbnailUrls']
        expect(urls.length).to eq(2)
      end

      it "drops out-of-range widths and caps how many can be requested" do
        widths = [0, -100, 99_999] + (1..30).map { |i| i * 100 }
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              photos {
                urls(widths: #{widths.to_json})
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        urls = result['data']['entry']['photos'].first['urls']
        expect(urls.length).to eq(Types::PhotoType::MAX_WIDTHS)
      end

      it "does not return location data without authorization" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              photos {
                latitude
                longitude
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(response).to have_http_status(:success)
        photo = result['data']['entry']['photos'].first
        expect(photo['latitude']).to be_nil
        expect(photo['longitude']).to be_nil
      end

      it "returns location data with authorization" do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('GRAPHQL_AUTH_TOKEN').and_return('test-token')

        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              photos {
                latitude
                longitude
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url }, auth_token: 'test-token')

        expect(response).to have_http_status(:success)
        photo = result['data']['entry']['photos'].first
        expect(photo['latitude']).to be_present
        expect(photo['longitude']).to be_present
      end

      describe "place names" do
        let(:query) { 'query($url: String!) { entry(url: $url) { photos { location territories } } }' }

        before do
          entry.photos.each { |p| p.update!(country: 'Canada', locality: 'Banff', territories: [create(:territory, name: 'Ktunaxa')]) }
        end

        def photo_result(**opts)
          execute_query(query, variables: { url: entry.permalink_url }, **opts)['data']['entry']['photos'].first
        end

        it "are returned for entries that show their location" do
          expect(photo_result['location']).to include('Banff')
          expect(photo_result['territories']).to eq(['Ktunaxa'])
        end

        it "are left out of entries that hide their location" do
          entry.update!(show_location: false)

          expect(photo_result).to eq('location' => nil, 'territories' => nil)
        end

        it "are returned to authorized clients either way" do
          allow(ENV).to receive(:[]).and_call_original
          allow(ENV).to receive(:[]).with('GRAPHQL_AUTH_TOKEN').and_return('test-token')
          entry.update!(show_location: false)

          expect(photo_result(auth_token: 'test-token')['location']).to include('Banff')
        end
      end

      it "does not return download URL without authorization" do
        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              photos {
                downloadUrl
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url })

        expect(response).to have_http_status(:success)
        photo = result['data']['entry']['photos'].first
        expect(photo['downloadUrl']).to be_nil
      end

      it "returns download URL with authorization" do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('GRAPHQL_AUTH_TOKEN').and_return('test-token')

        # Stub ActiveStorage URL generation to avoid needing host configuration
        allow_any_instance_of(ActiveStorage::Blob).to receive(:url).and_return('http://localhost/test-download.jpg')

        query = <<~GRAPHQL
          query($url: String!) {
            entry(url: $url) {
              photos {
                downloadUrl
              }
            }
          }
        GRAPHQL

        result = execute_query(query, variables: { url: entry.permalink_url }, auth_token: 'test-token')

        expect(response).to have_http_status(:success)
        photo = result['data']['entry']['photos'].first
        expect(photo['downloadUrl']).to be_present
      end
    end
  end

  describe "mutations" do
    describe "shareOnBluesky" do
      let!(:entry) do
        e = create(:entry, :published, :with_photo, blog: blog, user: user)
        e.photos.each { |p| attach_image_to_photo(p) }
        e
      end

      let(:mutation) do
        <<~GRAPHQL
          mutation($url: String!) {
            shareOnBluesky(input: { url: $url }) {
              entry {
                id
                title
              }
              errors
            }
          }
        GRAPHQL
      end

      it "requires authorization" do
        result = execute_query(mutation, variables: { url: entry.permalink_url })

        expect(response).to have_http_status(:success)
        expect(result['errors']).to be_present
        expect(result['errors'].first['message']).to include("permission")
      end

      it "queues Bluesky share when authorized" do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('GRAPHQL_AUTH_TOKEN').and_return('test-token')

        # Clear any previously queued jobs
        BlueskyJob.jobs.clear

        result = execute_query(mutation, variables: { url: entry.permalink_url }, auth_token: 'test-token')

        expect(response).to have_http_status(:success)
        expect(result['data']['shareOnBluesky']['entry']).to be_present
        expect(result['data']['shareOnBluesky']['errors']).to be_empty
        expect(BlueskyJob.jobs.size).to eq(1)
      end

      it "returns error for non-existent entry" do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('GRAPHQL_AUTH_TOKEN').and_return('test-token')

        result = execute_query(mutation, variables: { url: 'https://example.com/nonexistent' }, auth_token: 'test-token')

        expect(response).to have_http_status(:success)
        expect(result['errors']).to be_present
        expect(result['errors'].first['message']).to eq("Entry not found")
      end

      it "returns generic error when an unexpected error occurs" do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('GRAPHQL_AUTH_TOKEN').and_return('test-token')
        allow(BlueskyJob).to receive(:perform_async).and_raise(StandardError, "connection failed")

        result = execute_query(mutation, variables: { url: entry.permalink_url }, auth_token: 'test-token')

        expect(response).to have_http_status(:success)
        mutation_data = result['data']['shareOnBluesky']
        expect(mutation_data['entry']).to be_nil
        expect(mutation_data['errors']).to eq(["Something went wrong"])
      end
    end
  end

  describe "OPTIONS /graphql" do
    it "returns OK for CORS preflight" do
      process :options, graphql_path

      expect(response).to have_http_status(:success)
      expect(response.body).to eq('OK')
    end
  end

  describe "CORS headers" do
    it "includes CORS headers on POST requests" do
      execute_query("{ blog { id } }")

      expect(response).to have_http_status(:success)
      expect(response.headers['Access-Control-Allow-Origin']).to eq('*')
      expect(response.headers['Access-Control-Allow-Methods']).to eq('POST')
      expect(response.headers['Access-Control-Allow-Headers']).to include('content-type')
    end

    it "includes CORS headers on OPTIONS requests" do
      process :options, graphql_path

      expect(response).to have_http_status(:success)
      expect(response.headers['Access-Control-Allow-Origin']).to eq('*')
      expect(response.headers['Access-Control-Allow-Methods']).to eq('POST')
    end
  end

  describe "error handling" do
    it "handles invalid queries gracefully" do
      result = execute_query("{ invalidField }")

      expect(response).to have_http_status(:success)
      expect(result['errors']).to be_present
    end

    it "handles empty string variables" do
      post graphql_path,
           params: { query: "{ blog { id } }", variables: "" }.to_json,
           headers: { 'Content-Type' => 'application/json' }

      expect(response).to have_http_status(:success)
      result = JSON.parse(response.body)
      expect(result['data']['blog']).to be_present
    end

    it "handles nil variables" do
      post graphql_path,
           params: { query: "{ blog { id } }", variables: nil }.to_json,
           headers: { 'Content-Type' => 'application/json' }

      expect(response).to have_http_status(:success)
      result = JSON.parse(response.body)
      expect(result['data']['blog']).to be_present
    end

    it "returns structured JSON error in production" do
      allow(Rails.env).to receive(:development?).and_return(false)
      allow(DenaliSchema).to receive(:execute).and_raise(StandardError, "unexpected error")

      post graphql_path,
           params: { query: "{ blog { id } }" }.to_json,
           headers: { 'Content-Type' => 'application/json' }

      expect(response).to have_http_status(:internal_server_error)
      result = JSON.parse(response.body)
      expect(result['errors']).to be_present
      expect(result['errors'].first['message']).to eq("Internal server error")
    end
  end

  describe "malformed variables" do
    it "answers 400 when variables aren't valid JSON" do
      post graphql_path, params: { query: '{ blog { name } }', variables: '{not json' }

      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)['errors'].first['message']).to eq('Variables must be a JSON object')
    end
  end
end
