module EntriesHelper
  # A permanent Atom ID for an entry: its ID and the day it was published, neither of which
  # changes. The IDs used to be built from the permalink (which has the slug in it) and the
  # modified date, so feed readers took an edited entry for a new one.
  def atom_entry_id(entry)
    atom_tag("#{root_url}entries/#{entry.id}", entry.published_at.utc)
  end

  # A permanent Atom ID for a feed, dated from the day the blog was created rather than from its
  # newest entry.
  def atom_feed_id(url)
    atom_tag(url, @photoblog.created_at.utc)
  end

  def atom_tag(url, date)
    tag = url.gsub(/^http(s)?:\/\//, '').gsub('#', '/').split('/')
    # The authority of a tag URI is a domain name, without a port.
    tag[0] = "tag:#{tag[0].sub(/:\d+\z/, '')},#{date.strftime('%Y-%m-%d')}:"
    tag.join('/')
  end

  def entry_photo_widths(photo, key)
    PHOTOS[key]['srcset'].uniq.sort.reject { |width| width > photo.width }
  end

  # Generates a paragraph with camera, lens, and film details
  def feed_camera_details(photo)
    return if photo.camera.blank?

    details = []
    details << "Photographed with #{photo.camera.article} #{photo.camera.display_name}"
    details << "+ #{photo.lens.display_name}" if photo.lens.present? && !photo.camera.is_phone?
    details << "on #{photo.film.display_name}" if photo.film.present?

    safe_join(["📷 #{details.join(' ')}", tag.br])
  end

  # Generates a paragraph with EXIF details like focal length, exposure, aperture, and ISO
  def feed_exif(photo)
    return if photo.film.present?

    details = []
    details << "#{photo.focal_length_with_unit} focal length" if photo.focal_length.present?
    if photo.exposure.present? && photo.f_number.present?
      details << safe_join([photo.formatted_exposure, ' at ', tag.i('f'), photo.formatted_aperture.delete_prefix('f')])
    elsif photo.exposure.present?
      details << photo.formatted_exposure
    elsif photo.f_number.present?
      details << photo.formatted_aperture
    end
    details << "ISO #{photo.iso}" if photo.iso.present?

    safe_join(['🎞️ ', safe_join(details, ' – '), tag.br])
  end

  # Generates a paragraph with location and territories details
  def feed_location(photo)
    return if photo.formatted_location.blank? && photo.territories.empty?

    details = []
    details << photo.formatted_location if photo.formatted_location.present?
    details << "#{photo.territory_list} land" if photo.territories.any?

    "📍 #{details.join(' – ')}"
  end
end
