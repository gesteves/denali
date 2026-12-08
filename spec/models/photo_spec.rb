require 'rails_helper'

RSpec.describe Photo, type: :model do
  let(:user) { create(:user) }
  let(:blog) { create(:blog) }
  let(:entry) { create(:entry, blog: blog, user: user) }

  describe 'associations' do
    it { should belong_to(:entry).optional }
    it { should belong_to(:camera).optional }
    it { should belong_to(:lens).optional }
    it { should belong_to(:film).optional }
    it { should belong_to(:park).optional }
    it { should have_many(:crops).dependent(:destroy) }
    it { should have_many(:photo_territories).dependent(:destroy) }
    it { should have_many(:territories).through(:photo_territories) }
  end

  describe 'touching entry' do
    it 'updating a photo should update entry' do
      photo = create(:photo, entry: entry)
      original_updated_at = entry.updated_at

      travel(1.second) { photo.update!(alt_text: 'Foo') }
      entry.reload

      expect(entry.updated_at).not_to eq(original_updated_at)
    end

    # The entry association is optional.
    it 'saves a photo without an entry' do
      photo = create(:photo, entry: nil)
      expect { photo.update!(alt_text: 'Foo', camera: create(:camera), latitude: 1, longitude: 1) }.not_to raise_error
    end

    it 'destroys an entry along with its photos' do
      photo = create(:photo, entry: entry, camera: create(:camera))
      expect { entry.destroy! }.not_to raise_error
      expect(Photo.exists?(photo.id)).to be false
    end
  end

  describe 'territory_list' do
    let(:territory1) { create(:territory, name: 'Shoshone-Bannock') }
    let(:territory2) { create(:territory, name: 'Eastern Shoshone') }
    let(:territory3) { create(:territory, name: 'Cheyenne') }

    it 'returns nil when no territories' do
      photo = create(:photo, entry: entry)
      expect(photo.territories).to be_empty
      expect(photo.territory_list).to be_nil
    end

    it 'formats single territory correctly' do
      photo = create(:photo, entry: entry)
      create(:photo_territory, photo: photo, territory: territory1)
      photo.reload

      expect(photo.territory_list).to eq('Shoshone-Bannock')
    end

    it 'formats two territories correctly' do
      photo = create(:photo, entry: entry)
      create(:photo_territory, photo: photo, territory: territory1)
      create(:photo_territory, photo: photo, territory: territory2)
      photo.reload

      expect(photo.territory_list).to eq('Shoshone-Bannock and Eastern Shoshone')
    end

    it 'formats three territories correctly' do
      photo = create(:photo, entry: entry)
      create(:photo_territory, photo: photo, territory: territory1)
      create(:photo_territory, photo: photo, territory: territory2)
      create(:photo_territory, photo: photo, territory: territory3)
      photo.reload

      expect(photo.territory_list).to eq('Shoshone-Bannock, Eastern Shoshone, and Cheyenne')
    end
  end

  describe 'mastodon_focal_point' do
    it 'returns empty array when focal points are nil' do
      photo = create(:photo, entry: entry, focal_x: nil, focal_y: nil)
      expect(photo.mastodon_focal_point).to eq([])
    end

    it 'transforms top-left (0, 0) to (-1, 1)' do
      photo = create(:photo, entry: entry, focal_x: 0, focal_y: 0)
      expect(photo.mastodon_focal_point).to eq([-1.0, 1.0])
    end

    it 'transforms center (0.5, 0.5) to (0, 0)' do
      photo = create(:photo, entry: entry, focal_x: 0.5, focal_y: 0.5)
      expect(photo.mastodon_focal_point).to eq([0, 0])
    end

    it 'transforms bottom-right (1, 1) to (1, -1)' do
      photo = create(:photo, entry: entry, focal_x: 1.0, focal_y: 1.0)
      expect(photo.mastodon_focal_point).to eq([1.0, -1.0])
    end
  end

  describe 'formatted methods' do
    describe '#formatted_aperture' do
      it 'returns empty string when f_number is blank' do
        photo = create(:photo, entry: entry, f_number: nil)
        expect(photo.formatted_aperture).to eq('')
      end

      it 'formats aperture correctly' do
        photo = create(:photo, entry: entry, f_number: 2.8)
        expect(photo.formatted_aperture).to eq('f/2.8')
      end
    end

    describe '#formatted_exposure' do
      it 'returns empty string when exposure is blank' do
        photo = create(:photo, entry: entry, exposure: nil)
        expect(photo.formatted_exposure).to eq('')
      end

      it 'formats fractional exposure correctly' do
        photo = create(:photo, entry: entry, exposure: '1/250')
        expect(photo.formatted_exposure).to eq('1/250″')
      end
    end

    describe '#focal_length_with_unit' do
      it 'returns empty string when focal_length is blank' do
        photo = create(:photo, entry: entry, focal_length: nil)
        expect(photo.focal_length_with_unit).to eq('')
      end

      it 'formats focal length with unit' do
        photo = create(:photo, entry: entry, focal_length: 50)
        expect(photo.focal_length_with_unit).to eq('50 mm')
      end
    end

    describe '#formatted_exif' do
      it 'combines all exif data' do
        photo = create(:photo, :with_exif, entry: entry)
        expect(photo.formatted_exif).to include('50 mm')
        expect(photo.formatted_exif).to include('f/2.8')
        expect(photo.formatted_exif).to include('ISO 400')
      end
    end
  end

  describe 'dimension helpers' do
    describe '#has_dimensions?' do
      it 'returns false when width or height is missing' do
        photo = create(:photo, entry: entry)
        allow(photo).to receive(:width).and_return(nil)
        allow(photo).to receive(:height).and_return(nil)
        expect(photo.has_dimensions?).to be false
      end
    end

    describe '#ensure_analyzed!' do
      let(:photo) { create(:photo, entry: entry) }

      it 'analyzes the image to populate dimensions when missing' do
        # Attach without analyzing so the blob has no width/height metadata yet.
        photo.image.attach(
          io: File.open(Rails.root.join('spec/fixtures/images/rusty.jpg')),
          filename: 'rusty.jpg'
        )
        expect(photo.has_dimensions?).to be false

        photo.ensure_analyzed!
        photo.reload

        expect(photo.has_dimensions?).to be true
        expect(photo.width).to be > 0
        expect(photo.height).to be > 0
      end

      it 'is a no-op when dimensions are already present' do
        attach_image_to_photo(photo)
        expect(photo.has_dimensions?).to be true

        expect(photo.image).not_to receive(:analyze)
        photo.ensure_analyzed!
      end

      it 'does nothing when no image is attached' do
        expect(photo.image).not_to be_attached
        expect { photo.ensure_analyzed! }.not_to raise_error
      end
    end

    describe '#is_vertical?' do
      it 'returns true when height > width' do
        photo = create(:photo, entry: entry)
        allow(photo).to receive(:width).and_return(1000)
        allow(photo).to receive(:height).and_return(1500)
        allow(photo).to receive(:has_dimensions?).and_return(true)
        expect(photo.is_vertical?).to be true
      end
    end

    describe '#is_horizontal?' do
      it 'returns true when width > height' do
        photo = create(:photo, entry: entry)
        allow(photo).to receive(:width).and_return(1500)
        allow(photo).to receive(:height).and_return(1000)
        allow(photo).to receive(:has_dimensions?).and_return(true)
        expect(photo.is_horizontal?).to be true
      end
    end

    describe '#is_square?' do
      it 'returns true when width == height' do
        photo = create(:photo, entry: entry)
        allow(photo).to receive(:width).and_return(1000)
        allow(photo).to receive(:height).and_return(1000)
        allow(photo).to receive(:has_dimensions?).and_return(true)
        expect(photo.is_square?).to be true
      end
    end
  end

  describe '#bluesky_url' do
    let(:photo) { create(:photo, entry: entry) }

    it 'requests 4000px wide for a horizontal photo larger than 4000px' do
      allow(photo).to receive(:width).and_return(6000)
      allow(photo).to receive(:height).and_return(4000)
      allow(photo).to receive(:has_dimensions?).and_return(true)

      expect(photo).to receive(:url).with(hash_including(width: 4000, format: 'jpeg', quality: 80))
      photo.bluesky_url
    end

    it 'does not upscale a horizontal photo smaller than 4000px' do
      allow(photo).to receive(:width).and_return(3000)
      allow(photo).to receive(:height).and_return(2000)
      allow(photo).to receive(:has_dimensions?).and_return(true)

      expect(photo).to receive(:url).with(hash_including(width: 3000, format: 'jpeg', quality: 80))
      photo.bluesky_url
    end

    it 'scales a vertical photo taller than 4000px to fit 4000px height' do
      allow(photo).to receive(:width).and_return(4000)
      allow(photo).to receive(:height).and_return(6000)
      allow(photo).to receive(:has_dimensions?).and_return(true)

      expected_width = photo.width_from_height(4000)
      expect(photo).to receive(:url).with(hash_including(width: expected_width, format: 'jpeg', quality: 80))
      photo.bluesky_url
    end

    it 'does not upscale a vertical photo shorter than 4000px' do
      allow(photo).to receive(:width).and_return(2000)
      allow(photo).to receive(:height).and_return(3000)
      allow(photo).to receive(:has_dimensions?).and_return(true)

      expect(photo).to receive(:url).with(hash_including(width: 2000, format: 'jpeg', quality: 80))
      photo.bluesky_url
    end

    it 'falls back to 4000px when dimensions are unknown' do
      allow(photo).to receive(:width).and_return(nil)
      allow(photo).to receive(:height).and_return(nil)
      allow(photo).to receive(:has_dimensions?).and_return(false)

      expect(photo).to receive(:url).with(hash_including(width: 4000, format: 'jpeg', quality: 80))
      photo.bluesky_url
    end
  end

  describe '#standard_site_url' do
    let(:photo) { create(:photo, entry: entry) }

    def with_dimensions(width, height)
      allow(photo).to receive(:width).and_return(width)
      allow(photo).to receive(:height).and_return(height)
      allow(photo).to receive(:has_dimensions?).and_return(!width.nil?)
    end

    it 'caps a horizontal photo at 1600px wide' do
      with_dimensions(6000, 4000)

      expect(photo).to receive(:url).with(hash_including(width: 1600, format: 'jpeg', quality: 85))
      photo.standard_site_url
    end

    it 'does not upscale a horizontal photo smaller than 1600px' do
      with_dimensions(1200, 800)

      expect(photo).to receive(:url).with(hash_including(width: 1200, format: 'jpeg', quality: 85))
      photo.standard_site_url
    end

    it 'caps a vertical photo at 1600px tall' do
      with_dimensions(4000, 6000)

      expect(photo).to receive(:url).with(hash_including(width: photo.width_from_height(1600), format: 'jpeg', quality: 85))
      photo.standard_site_url
    end

    it 'does not upscale a vertical photo shorter than 1600px' do
      with_dimensions(800, 1200)

      expect(photo).to receive(:url).with(hash_including(width: 800, format: 'jpeg', quality: 85))
      photo.standard_site_url
    end

    it 'falls back to 1600px when dimensions are unknown' do
      with_dimensions(nil, nil)

      expect(photo).to receive(:url).with(hash_including(width: 1600, format: 'jpeg', quality: 85))
      photo.standard_site_url
    end

    # The lexicon puts no shape on coverImage, so the photo keeps its own. The exact hash matters
    # here: an aspect_ratio anywhere in it would make #calculate_crop work out a crop.
    it 'asks for no crop, so the photo keeps its own aspect ratio' do
      with_dimensions(6000, 4000)

      expect(photo).to receive(:url).with({ width: 1600, format: 'jpeg', quality: 85 })
      photo.standard_site_url
    end

    it 'is unlike the Facebook card, which does ask for a crop' do
      with_dimensions(6000, 4000)

      expect(photo).to receive(:url).with(hash_including(aspect_ratio: '1200:630'))
      photo.facebook_card_url
    end
  end

  describe '#black_and_white?' do
    it 'follows color, and is false until color is known' do
      expect(build(:photo, color: false)).to be_black_and_white
      expect(build(:photo, color: true)).not_to be_black_and_white
      expect(build(:photo, color: nil)).not_to be_black_and_white
    end
  end

  describe 'location helpers' do
    describe '#has_location?' do
      it 'returns false when coordinates are missing' do
        photo = create(:photo, entry: entry, latitude: nil, longitude: nil)
        expect(photo.has_location?).to be false
      end

      it 'returns true when coordinates are present' do
        photo = create(:photo, :with_location, entry: entry)
        expect(photo.has_location?).to be true
      end
    end

    describe '#formatted_location' do
      it 'uses a typographic apostrophe' do
        photo = build(:photo, entry: entry, location: "Martha's Vineyard", country: 'United States')
        expect(photo.formatted_location).to start_with("Martha’s Vineyard")
      end
    end
  end

  describe '#warm_cache' do
    # GET, not HEAD: an HTTP cache won't store a HEAD response, so a HEAD would
    # leave nothing behind for the download that follows to hit.
    it 'makes an HTTP GET request to the given URLs' do
      photo = create(:photo, entry: entry)
      url1 = 'https://example.com/image1.jpg'
      url2 = 'https://example.com/image2.jpg'

      expect(HTTParty).to receive(:get).with(url1, timeout: 30)
      expect(HTTParty).to receive(:get).with(url2, timeout: 30)

      photo.warm_cache(url1, url2)
    end

    it 'logs a warning and continues when a request fails' do
      photo = create(:photo, entry: entry)
      url = 'https://example.com/image.jpg'

      allow(HTTParty).to receive(:get).and_raise(Net::ReadTimeout.new('timed out'))

      expect(Rails.logger).to receive(:warn).with(/Failed to warm cache/)
      expect { photo.warm_cache(url) }.not_to raise_error
    end
  end

  describe 'scopes' do
    describe '.needs_alt_text_review' do
      it 'returns photos with blank alt_text' do
        photo1 = create(:photo, entry: entry, alt_text: nil)
        photo2 = create(:photo, entry: entry, alt_text: '')
        photo3 = create(:photo, entry: entry, alt_text: 'Has alt text')

        results = Photo.needs_alt_text_review
        expect(results).to include(photo1, photo2)
        expect(results).not_to include(photo3)
      end

      it 'returns photos with alt_text_needs_review true' do
        photo1 = create(:photo, entry: entry, alt_text: 'Auto text', alt_text_needs_review: true)
        photo2 = create(:photo, entry: entry, alt_text: 'Approved text', alt_text_needs_review: false)

        results = Photo.needs_alt_text_review
        expect(results).to include(photo1)
        expect(results).not_to include(photo2)
      end
    end
  end

  describe 'standard.site' do
    # The first photo is the entry's cover image, and replacing it changes no column the entry's
    # own callback watches.
    it 'queues a document sync when a photo changes' do
      blog = create(:blog, :on_standard_site)
      entry = create(:entry, :published, blog: blog, user: create(:user))
      StandardSiteJob.jobs.clear

      create(:photo, entry: entry)

      expect(StandardSiteJob.jobs.map { |job| job['args'] }).to include(['sync_document', entry.id])
    end

    # A draft has no record to update, and each sync it caused used to cost a delete.
    it "doesn't sync a draft entry's record when one of its photos changes" do
      blog = create(:blog, :on_standard_site)
      entry = create(:entry, :draft, blog: blog, user: create(:user))
      photo = create(:photo, entry: entry)
      StandardSiteJob.jobs.clear

      photo.update!(alt_text: 'A different description')

      expect(StandardSiteJob.jobs).to be_empty
    end

    it 'queues nothing for a blog that names no account' do
      entry = create(:entry, :published, blog: create(:blog), user: create(:user))
      StandardSiteJob.jobs.clear

      create(:photo, entry: entry)

      expect(StandardSiteJob.jobs).to be_empty
    end
  end

  describe 'URLs before the image has been analyzed' do
    let(:photo) { create(:entry, :published, :with_photo, blog: create(:blog), user: create(:user)).photos.first }

    before do
      attach_image_to_photo(photo)
      allow(photo).to receive(:width).and_return(nil)
      allow(photo).to receive(:height).and_return(nil)
    end

    it 'builds an uncropped URL instead of raising when an aspect ratio is asked for' do
      expect(photo.url(width: 640, aspect_ratio: '1:1')).to include('width=640')
      expect(photo.facebook_card_url).to include('width=1200')
    end

    it 'builds a URL when a width and height are asked for' do
      expect(photo.url(width: 1200, height: 628)).to include('width=1200')
    end
  end
end
