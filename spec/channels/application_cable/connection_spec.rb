require 'rails_helper'

RSpec.describe ApplicationCable::Connection, type: :channel do
  let(:user) { create(:user) }
  let(:session_key) { Rails.application.config.session_options[:key] }

  # The test jar reads a Hash as cookie options, so the session goes in as its value.

  it 'connects with a signed-in session' do
    cookies.encrypted[session_key] = { value: { 'session_id' => SecureRandom.hex, 'user_id' => user.id } }

    connect '/cable'

    expect(connection.current_user).to eq(user)
  end

  it 'rejects a connection without a session' do
    expect { connect '/cable' }.to have_rejected_connection
  end

  it 'rejects a session without a user' do
    cookies.encrypted[session_key] = { value: { 'session_id' => SecureRandom.hex } }

    expect { connect '/cable' }.to have_rejected_connection
  end

  it 'rejects a session for a user that no longer exists' do
    cookies.encrypted[session_key] = { value: { 'session_id' => SecureRandom.hex, 'user_id' => user.id } }
    user.destroy

    expect { connect '/cable' }.to have_rejected_connection
  end
end
