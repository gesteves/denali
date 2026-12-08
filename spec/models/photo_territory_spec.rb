require 'rails_helper'

RSpec.describe PhotoTerritory, type: :model do
  describe 'associations' do
    it { should belong_to(:photo) }
    it { should belong_to(:territory) }
  end

  it 'goes when its territory does, leaving the photo' do
    entry = create(:entry, :published, :with_photo, blog: create(:blog), user: create(:user))
    photo = entry.photos.first
    territory = create(:territory)
    photo.territories << territory

    expect { territory.destroy }.to change(described_class, :count).by(-1)
    expect(Photo.exists?(photo.id)).to be true
  end
end
