require 'mini_magick'
class ColorDetectionJob < ApplicationJob
  # How far a photo may be from its own grayscale version and still count as
  # black and white, as a percentage of the full range. Real black and white
  # photos compare at exactly 0; color ones start around 4.
  DEFAULT_THRESHOLD = 1

  # `compare` exits with 0 when the images match, 1 when they differ, and 2 when
  # it couldn't compare them at all.
  COMPARE_FAILED = 2

  def perform(photo_id)
    photo = Photo.find(photo_id)
    photo.ensure_analyzed!
    raise UnprocessedPhotoError unless photo.has_dimensions?

    # Raises if the comparison can't run (a fetch or ImageMagick failure), so
    # Sidekiq retries it rather than the photo being recorded as color.
    is_bw = is_black_and_white?(photo)
    photo.color = !is_bw
    photo.save
  end

  private

  def is_black_and_white?(photo)
    # Load the images with MiniMagick
    original_image = MiniMagick::Image.open(photo.url(width: 300))
    grayscaled_image = MiniMagick::Image.open(photo.url(width: 300, grayscale: true))

    threshold = ENV.fetch('MAE_THRESHOLD', DEFAULT_THRESHOLD).to_f
    mean_absolute_error(original_image.path, grayscaled_image.path) * 100 <= threshold
  end

  # The mean absolute error between two images, from 0 (identical) to 1.
  #
  # `compare` reports the metric on stderr, as `8712.95 (0.132951)`, and exits
  # with 1 whenever the images differ at all. MiniMagick treats any non-zero
  # exit as a failure, so its error handling is turned off and the exit status
  # is checked here instead.
  def mean_absolute_error(path, other_path)
    compare_tool = MiniMagick::Tool.new("compare")
    compare_tool.metric('mae')
    compare_tool << path
    compare_tool << other_path
    compare_tool << 'null:'

    stderr, status = nil
    compare_tool.call(errors: false, warnings: false) { |_stdout, err, exit_status| stderr, status = err, exit_status }

    normalized = stderr.to_s[/\(([\d.eE+-]+)\)/, 1]
    if status.to_i >= COMPARE_FAILED || normalized.nil?
      raise MiniMagick::Error, "compare failed with status #{status.inspect}: #{stderr}"
    end

    normalized.to_f
  end
end
