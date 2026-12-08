require 'rails_helper'

RSpec.describe Instagram do
  let(:app_id) { 'test_app_id' }
  let(:app_secret) { 'test_app_secret' }
  let(:access_token) { 'test_access_token' }
  let(:refreshed_token) { 'refreshed_test_token' }
  let(:user) { create(:user) }
  let(:social_account) { create(:social_account, :instagram, user: user, access_token: access_token, connected_at: Time.current) }

  # Helper to stub token refresh
  def stub_token_refresh(from_token: access_token, to_token: refreshed_token, success: true)
    if success
      stub_request(:get, "#{described_class::INSTAGRAM_BASIC_API_BASE}/refresh_access_token")
        .with(query: hash_including(grant_type: 'ig_refresh_token'))
        .to_return(
          status: 200,
          body: { access_token: to_token, expires_in: 5184000 }.to_json
        )
    else
      stub_request(:get, "#{described_class::INSTAGRAM_BASIC_API_BASE}/refresh_access_token")
        .with(query: hash_including(grant_type: 'ig_refresh_token'))
        .to_return(status: 400, body: { error: 'invalid_token' }.to_json)
    end
  end

  describe '#initialize' do
    context 'with fresh token (connected recently)' do
      it 'does not refresh the token' do
        expect(HTTParty).not_to receive(:get).with(/refresh_access_token/, anything)

        described_class.new(app_id: app_id, app_secret: app_secret, social_account: social_account)
      end
    end

    context 'with expiring token (connected more than 30 days ago)' do
      let(:social_account) { create(:social_account, :instagram, user: user, access_token: access_token, connected_at: 31.days.ago) }

      before { stub_token_refresh }

      it 'refreshes and persists the token' do
        described_class.new(app_id: app_id, app_secret: app_secret, social_account: social_account)

        social_account.reload
        expect(social_account.access_token).to eq(refreshed_token)
        expect(social_account.connected_at).to be_within(1.second).of(Time.current)
      end
    end

    # The token still works for weeks after it's due a refresh, so a failed one mustn't stop a post.
    context 'when token refresh fails' do
      let(:social_account) { create(:social_account, :instagram, user: user, access_token: access_token, connected_at: 31.days.ago) }

      before do
        stub_request(:get, "#{described_class::INSTAGRAM_BASIC_API_BASE}/refresh_access_token")
          .with(query: hash_including(grant_type: 'ig_refresh_token'))
          .to_return(status: 400, body: { error: 'invalid_token' }.to_json)
      end

      it 'keeps the current token and reports the failure' do
        expect(Bugsnag).to receive(:notify).with(an_instance_of(RuntimeError))

        expect {
          described_class.new(app_id: app_id, app_secret: app_secret, social_account: social_account)
        }.not_to raise_error
        expect(social_account.reload.access_token).to eq(access_token)
      end
    end
  end

  describe 'feed post steps' do
    let(:ig_account_id) { social_account.uid }
    let(:media_endpoint) { "#{described_class::INSTAGRAM_GRAPH_API_BASE}/#{ig_account_id}/media" }
    let(:publish_endpoint) { "#{described_class::INSTAGRAM_GRAPH_API_BASE}/#{ig_account_id}/media_publish" }
    let(:instagram) { described_class.new(app_id: app_id, app_secret: app_secret, social_account: social_account) }

    describe '#create_media_container' do
      before do
        stub_request(:post, media_endpoint).to_return(status: 200, body: { id: 'container_123' }.to_json)
      end

      it 'creates a container and returns its ID' do
        id = instagram.create_media_container(image_url: 'https://example.com/photo.jpg', caption: 'Test caption', alt_text: 'A photo')

        expect(id).to eq('container_123')
        expect(WebMock).to have_requested(:post, media_endpoint)
          .with(headers: { 'Authorization' => "Bearer #{access_token}" },
                body: hash_including('image_url' => 'https://example.com/photo.jpg', 'caption' => 'Test caption', 'alt_text' => 'A photo'))
      end
    end

    describe '#create_carousel_items' do
      let(:photos) { [{ url: 'https://example.com/1.jpg', alt_text: 'One' }, { url: 'https://example.com/2.jpg', alt_text: 'Two' }] }

      before do
        stub_request(:post, media_endpoint).to_return(
          { status: 200, body: { id: 'item_1' }.to_json },
          { status: 200, body: { id: 'item_2' }.to_json }
        )
      end

      # The carousel's own container can only be made once Meta has processed these.
      it 'creates a container per photo, without waiting for them' do
        expect(instagram.create_carousel_items(photos)).to eq(%w[item_1 item_2])
        expect(WebMock).not_to have_requested(:get, /graph\.instagram\.com/)
      end

      it 'needs between 2 and 10 photos' do
        expect { instagram.create_carousel_items(photos.take(1)) }.to raise_error(ArgumentError)
        expect { instagram.create_carousel_items(photos * 6) }.to raise_error(ArgumentError)
      end
    end

    describe '#create_carousel_container' do
      it 'creates a carousel holding the given containers' do
        stub_request(:post, media_endpoint).to_return(status: 200, body: { id: 'carousel_123' }.to_json)

        expect(instagram.create_carousel_container(children: %w[item_1 item_2], caption: 'Test caption')).to eq('carousel_123')
        expect(WebMock).to have_requested(:post, media_endpoint)
          .with(body: hash_including('media_type' => 'CAROUSEL', 'children' => 'item_1,item_2', 'caption' => 'Test caption'))
      end
    end

    describe '#container_status' do
      it "returns the container's status code and Meta's explanation" do
        stub_request(:get, "#{described_class::INSTAGRAM_GRAPH_API_BASE}/container_123")
          .with(query: { fields: 'status_code,status' })
          .to_return(status: 200, body: { status_code: 'ERROR', status: 'Error: image could not be fetched' }.to_json)

        expect(instagram.container_status('container_123')).to eq('code' => 'ERROR', 'error' => 'Error: image could not be fetched')
      end
    end

    describe '#publish_container' do
      it 'publishes the container and returns the media ID' do
        stub_request(:post, publish_endpoint).to_return(status: 200, body: { id: 'media_123' }.to_json)

        expect(instagram.publish_container('container_123')['id']).to eq('media_123')
        expect(WebMock).to have_requested(:post, publish_endpoint).with(body: { creation_id: 'container_123' }.to_json)
      end
    end
  end

  describe '#create_story_container' do
    let(:photo_url) { 'https://example.com/story.jpg' }
    let(:story_container_id) { 'story_123' }
    let(:ig_account_id) { social_account.uid }
    let(:media_endpoint) { "#{described_class::INSTAGRAM_GRAPH_API_BASE}/#{ig_account_id}/media" }
    let(:publish_endpoint) { "#{described_class::INSTAGRAM_GRAPH_API_BASE}/#{ig_account_id}/media_publish" }
    let(:instagram) { described_class.new(app_id: app_id, app_secret: app_secret, social_account: social_account) }

    before do
      stub_request(:post, media_endpoint)
        .to_return(status: 200, body: { id: story_container_id }.to_json)

      stub_request(:get, "#{described_class::INSTAGRAM_GRAPH_API_BASE}/#{story_container_id}")
        .with(query: { fields: 'status_code,status' })
        .to_return(status: 200, body: { status_code: 'FINISHED' }.to_json)

      stub_request(:post, publish_endpoint)
        .to_return(status: 200, body: { id: 'published_story_123' }.to_json)
    end

    it 'creates the container without waiting for it or publishing it' do
      expect(instagram.create_story_container(photo_url: photo_url)).to eq(story_container_id)
      expect(WebMock).not_to have_requested(:post, publish_endpoint)
    end

    it 'sends STORIES media type' do
      instagram.create_story_container(photo_url: photo_url)
      expect(WebMock).to have_requested(:post, media_endpoint)
        .with(body: hash_including('media_type' => 'STORIES'))
    end
  end

  describe '#post_comment' do
    let(:media_id) { 'media_456' }
    let(:message) { 'Great photo!' }
    let(:comments_endpoint) { "#{described_class::INSTAGRAM_GRAPH_API_BASE}/#{media_id}/comments" }
    let(:instagram) { described_class.new(app_id: app_id, app_secret: app_secret, social_account: social_account) }

    context 'with successful response' do
      before do
        stub_request(:post, comments_endpoint)
          .with(query: { message: message })
          .to_return(status: 200, body: { id: 'comment_123' }.to_json)
      end

      it 'posts a comment and returns the response' do
        response = instagram.post_comment(media_id: media_id, message: message)
        expect(response['id']).to eq('comment_123')
      end
    end

    context 'with blank message' do
      it 'raises ArgumentError' do
        expect {
          instagram.post_comment(media_id: media_id, message: '')
        }.to raise_error(ArgumentError, /Message cannot be blank/)
      end
    end

    context 'with failed response' do
      before do
        stub_request(:post, comments_endpoint)
          .with(query: { message: message })
          .to_return(status: 400, body: { error: { message: 'Invalid request', type: 'OAuthException', code: 100 } }.to_json)
      end

      it 'raises an error' do
        expect {
          instagram.post_comment(media_id: media_id, message: message)
        }.to raise_error(RuntimeError, /Failed to post comment/)
      end
    end

    context 'with a transient error response' do
      before do
        stub_request(:post, comments_endpoint)
          .with(query: { message: message })
          .to_return(
            status: 400,
            body: { error: { message: 'An unexpected error has occurred.', type: 'OAuthException', is_transient: true, code: 2 } }.to_json
          )
      end

      it 'raises MetaTransientError' do
        expect {
          instagram.post_comment(media_id: media_id, message: message)
        }.to raise_error(MetaTransientError, /Failed to post comment/)
      end
    end
  end

  describe 'transient error handling' do
    let(:ig_account_id) { social_account.uid }
    let(:media_endpoint) { "#{described_class::INSTAGRAM_GRAPH_API_BASE}/#{ig_account_id}/media" }
    let(:instagram) { described_class.new(app_id: app_id, app_secret: app_secret, social_account: social_account) }

    context 'when create_media_container returns a transient error' do
      before do
        stub_request(:post, media_endpoint)
          .to_return(
            status: 400,
            body: { error: { message: 'An unexpected error has occurred.', type: 'OAuthException', is_transient: true, code: 2 } }.to_json
          )
      end

      it 'raises MetaTransientError' do
        expect {
          instagram.create_media_container(image_url: 'https://example.com/photo.jpg', alt_text: 'Test', caption: 'Test')
        }.to raise_error(MetaTransientError, /Failed to create media container/)
      end
    end

    context 'when create_media_container returns a media download error' do
      before do
        stub_request(:post, media_endpoint)
          .to_return(
            status: 400,
            body: { error: { message: 'An unknown error occurred', type: 'OAuthException', is_transient: false, code: 1, error_subcode: 2207052 } }.to_json
          )
      end

      it 'raises MetaMediaDownloadError' do
        expect {
          instagram.create_media_container(image_url: 'https://example.com/photo.jpg', alt_text: 'Test', caption: 'Test')
        }.to raise_error(MetaMediaDownloadError, /Failed to create media container/)
      end
    end

    # Until the account is reconnected, every attempt gets the same answer.
    context 'when Meta refuses the access token' do
      before do
        stub_request(:post, media_endpoint)
          .to_return(
            status: 400,
            body: { error: { message: 'Invalid token', type: 'OAuthException', is_transient: false, code: 190 } }.to_json
          )
      end

      it 'raises MetaAuthError' do
        expect {
          instagram.create_media_container(image_url: 'https://example.com/photo.jpg', alt_text: 'Test', caption: 'Test')
        }.to raise_error(MetaAuthError, /Failed to create media container/)
      end
    end

    context 'when the caption is too long' do
      before do
        stub_request(:post, media_endpoint)
          .to_return(
            status: 400,
            body: { error: { message: 'The caption must be at most 2200 characters long.', type: 'OAuthException', code: 100 } }.to_json
          )
      end

      it 'raises MetaCaptionTooLongError' do
        expect {
          instagram.create_media_container(image_url: 'https://example.com/photo.jpg', alt_text: 'Test', caption: 'Test')
        }.to raise_error(MetaCaptionTooLongError)
      end
    end

    context 'when create_media_container returns a non-transient error' do
      before do
        stub_request(:post, media_endpoint)
          .to_return(
            status: 400,
            body: { error: { message: 'Invalid parameter', type: 'OAuthException', is_transient: false, code: 100 } }.to_json
          )
      end

      it 'raises RuntimeError' do
        expect {
          instagram.create_media_container(image_url: 'https://example.com/photo.jpg', alt_text: 'Test', caption: 'Test')
        }.to raise_error(RuntimeError, /Failed to create media container/)
      end
    end
  end

  describe 'constants' do
    it 'has correct API base URLs' do
      expect(described_class::INSTAGRAM_GRAPH_API_BASE).to eq('https://graph.instagram.com/v24.0')
      expect(described_class::INSTAGRAM_BASIC_API_BASE).to eq('https://graph.instagram.com')
    end

    it 'has token refresh threshold' do
      expect(described_class::TOKEN_REFRESH_THRESHOLD_DAYS).to eq(30)
    end
  end
end
