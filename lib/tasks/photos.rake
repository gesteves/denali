namespace :photos do
  desc 'Queue color detection for photos that have none (those whose detection job failed)'
  task :detect_missing_colors => :environment do
    dry_run = ENV['DRY_RUN'] == 'true' || ENV['DRY_RUN'] == '1'
    photos = Photo.where(color: nil)

    puts "DRY RUN!\n\n" if dry_run
    puts "Photos without a color detection result: #{photos.count}"
    next if dry_run

    photos.in_batches(of: 500) do |batch|
      ColorDetectionJob.perform_bulk(batch.pluck(:id).map { |id| [id] })
    end
    puts 'Queued.'
  end
end
