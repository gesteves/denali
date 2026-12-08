require 'rails_helper'

RSpec.describe 'photos rake tasks', type: :task do
  let(:blog) { create(:blog) }
  let(:user) { create(:user) }
  let(:entry) { create(:entry, :published, :with_photos, photos_count: 2, blog: blog, user: user) }

  describe 'photos:detect_missing_colors' do
    let!(:undetected) { entry.photos.first.tap { |p| p.update_columns(color: nil) } }
    let!(:detected) { entry.photos.second.tap { |p| p.update_columns(color: true) } }

    before { ColorDetectionJob.clear }

    it 'queues detection only for photos without a result' do
      run_task('photos:detect_missing_colors')

      expect(ColorDetectionJob.jobs.map { |job| job['args'] }).to eq([[undetected.id]])
    end

    it 'queues nothing on a dry run' do
      run_task('photos:detect_missing_colors', 'DRY_RUN' => 'true')

      expect(ColorDetectionJob.jobs).to be_empty
    end
  end
end
