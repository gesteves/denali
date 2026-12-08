require 'rails_helper'

# What config/initializers/acts_as_taggable.rb adds to tags.
RSpec.describe ActsAsTaggableOn::Tag do
  let(:blog) { create(:blog) }
  let(:user) { create(:user) }

  def tagged_entry(tags: nil, equipment: nil, created_at: Time.current)
    entry = create(:entry, :published, blog: blog, user: user)
    entry.tag_list = tags if tags
    entry.equipment_list = equipment if equipment
    entry.save!
    entry.taggings.update_all(created_at: created_at)
    entry
  end

  describe 'slugs' do
    it 'are set from the name, and follow a rename' do
      tag = described_class.create!(name: 'Grand Teton National Park')
      expect(tag.slug).to eq('grand-teton-national-park')
      expect(tag.to_param).to eq('grand-teton-national-park')

      tag.update!(name: 'Yellowstone')
      expect(tag.slug).to eq('yellowstone')
    end
  end

  describe '.for_contexts' do
    before do
      tagged_entry(tags: 'Landscape', equipment: 'Fujifilm')
    end

    it 'keeps tags used in the given contexts' do
      expect(described_class.for_contexts(contexts: ['tags']).pluck(:name)).to eq(['Landscape'])
    end

    it 'drops tags used in the excluded contexts' do
      expect(described_class.for_contexts(exclude_contexts: ['equipment']).pluck(:name)).to eq(['Landscape'])
    end

    it 'returns every tag when given neither' do
      expect(described_class.for_contexts.pluck(:name)).to contain_exactly('Landscape', 'Fujifilm')
    end
  end

  describe '.most_recently_used' do
    it 'orders tags by their newest tagging, leaving out equipment' do
      tagged_entry(tags: 'Older', created_at: 2.days.ago)
      tagged_entry(tags: 'Newer', equipment: 'Fujifilm', created_at: 1.hour.ago)

      expect(described_class.most_recently_used(limit: 5).map(&:name)).to eq(%w[Newer Older])
    end

    it 'honors the limit' do
      tagged_entry(tags: 'Older', created_at: 2.days.ago)
      tagged_entry(tags: 'Newer', created_at: 1.hour.ago)

      expect(described_class.most_recently_used(limit: 1).map(&:name)).to eq(['Newer'])
    end
  end

  describe '.matching' do
    it 'returns nothing for a blank query without asking Elasticsearch' do
      expect(Entry).not_to receive(:search)

      expect(described_class.matching('')).to eq([])
    end

    it 'returns nothing when Elasticsearch fails' do
      allow(Entry).to receive(:search).and_raise(Faraday::ConnectionFailed.new('down'))

      expect(described_class.matching('owls')).to eq([])
    end
  end

  describe '.related_to' do
    it 'returns nothing when Elasticsearch fails' do
      allow(Entry).to receive(:search).and_raise(Faraday::ConnectionFailed.new('down'))

      expect(described_class.related_to('Owls')).to eq([])
    end
  end
end
