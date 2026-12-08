require 'rails_helper'

RSpec.describe JobState do
  around do |example|
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = original
  end

  it 'keeps values in Rails.cache when no Redis of its own is configured' do
    expect(described_class.write('key', { 'container' => '1' }, expires_in: 1.minute)).to be true

    expect(described_class.read('key')).to eq({ 'container' => '1' })
    expect(described_class.exist?('key')).to be true
    expect(Rails.cache.read('key')).to eq({ 'container' => '1' })
  end

  it 'says so when the value could not be kept' do
    allow(Rails.cache).to receive(:write).and_return(false)

    expect(described_class.write('key', true, expires_in: 1.minute)).to be false
  end

  # Sidekiq's Redis never evicts, which the cache's does.
  it "uses Sidekiq's Redis when one is configured" do
    allow(Rails.configuration.x).to receive(:job_state_redis_url).and_return('redis://example.internal:6379/0')

    store = described_class.store

    expect(store).to be_a(ActiveSupport::Cache::RedisCacheStore)
    expect(store.options[:namespace]).to eq('job-state')
  ensure
    described_class.instance_variable_set(:@store, nil)
  end
end
