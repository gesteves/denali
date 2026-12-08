require 'rails_helper'

RSpec.describe ColorDetectionJob, type: :worker do
  let(:blog) { create(:blog) }
  let(:user) { create(:user) }
  let(:entry) { create(:entry, :published, :with_photo, blog: blog, user: user) }
  let(:photo) { entry.photos.first }

  before do
    attach_image_to_photo(photo)
  end

  describe '#perform' do
    before do
      # Stub photo.url to return a valid path for MiniMagick
      allow_any_instance_of(Photo).to receive(:url).and_return('http://example.com/photo.jpg')
    end

    # These run the real `compare`, which reports on stderr and exits with 1
    # whenever the two images differ. Stubbing its output is how the job came to
    # fail on every color photo without a spec noticing.
    def image_file(name, *args)
      path = Rails.root.join('tmp', "color_detection_#{name}_#{SecureRandom.hex(4)}.png").to_s
      MiniMagick.convert do |convert|
        args.each { |arg| convert << arg }
        convert << path
      end
      created_files << path
      double('MiniMagick::Image', path: path)
    end

    let(:created_files) { [] }
    after { FileUtils.rm_f(created_files) }

    it 'detects color photo and sets flags correctly' do
      original = image_file('color', '-size', '40x40', 'xc:red')
      grayscale = image_file('color_gray', '-size', '40x40', 'xc:red', '-colorspace', 'Gray')
      allow(MiniMagick::Image).to receive(:open).and_return(original, grayscale)

      described_class.new.perform(photo.id)
      photo.reload

      expect(photo.color).to be true
      expect(photo).not_to be_black_and_white
    end

    it 'detects black and white photo and sets flags correctly' do
      original = image_file('bw', '-size', '40x40', 'gradient:black-white')
      grayscale = image_file('bw_gray', '-size', '40x40', 'gradient:black-white', '-colorspace', 'Gray')
      allow(MiniMagick::Image).to receive(:open).and_return(original, grayscale)

      described_class.new.perform(photo.id)
      photo.reload

      expect(photo.color).to be false
      expect(photo).to be_black_and_white
    end

    it 'counts a photo that is barely off its grayscale version as black and white' do
      original = image_file('near', '-size', '40x40', 'xc:rgb(128,128,129)')
      grayscale = image_file('near_gray', '-size', '40x40', 'xc:rgb(128,128,128)')
      allow(MiniMagick::Image).to receive(:open).and_return(original, grayscale)

      described_class.new.perform(photo.id)

      expect(photo.reload.color).to be false
    end

    it 'raises for a retry when compare cannot read an image' do
      photo.update_columns(color: nil)
      original = image_file('unreadable', '-size', '40x40', 'xc:red')
      missing = double('MiniMagick::Image', path: Rails.root.join('tmp', 'color_detection_missing.png').to_s)
      allow(MiniMagick::Image).to receive(:open).and_return(original, missing)

      expect { described_class.new.perform(photo.id) }.to raise_error(MiniMagick::Error, /compare failed/)
      expect(photo.reload.color).to be_nil
    end

    # A failed comparison used to save the photo as color, and nothing retried it.
    it 'raises for a retry when the comparison fails, leaving the photo unchanged' do
      photo.update_columns(color: false)
      allow(MiniMagick::Image).to receive(:open).and_raise(StandardError.new('Test error'))

      expect { described_class.new.perform(photo.id) }.to raise_error(StandardError, 'Test error')
      photo.reload

      expect(photo.color).to be false
      expect(photo).to be_black_and_white
    end

    it 'ensures the photo is analyzed before processing' do
      allow(MiniMagick::Image).to receive(:open).and_raise(StandardError.new('Test error'))

      expect_any_instance_of(Photo).to receive(:ensure_analyzed!)

      expect { described_class.new.perform(photo.id) }.to raise_error(StandardError)
    end
  end
end
