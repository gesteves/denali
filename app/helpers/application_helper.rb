module ApplicationHelper

  def responsive_image_tag(photo:, srcset: [3360], src: nil, sizes: '100vw', aspect_ratio: nil, html_options: {})
    return placeholder_image_tag(srcset: srcset, sizes: sizes, aspect_ratio: aspect_ratio, html_options: html_options) unless photo&.has_dimensions?
    # format=auto lets Cloudflare negotiate avif/webp/jpeg from the Accept
    # header, so a single srcset replaces per-format <source> elements.
    crop = photo.calculate_crop({ aspect_ratio: aspect_ratio }.compact)
    opts = { crop: crop, aspect_ratio: aspect_ratio, format: 'auto' }.compact
    image_src, image_srcset = photo.srcset(srcset: srcset, src: src, opts: opts)
    html_options.reverse_merge!({
      src: image_src,
      srcset: image_srcset,
      sizes: sizes,
      width: photo.width,
      height: aspect_ratio.present? ? photo.height_from_aspect_ratio(aspect_ratio) : photo.height,
      alt: photo.alt_text,
      loading: 'lazy',
      decoding: 'async'
    })
    content_tag :img, nil, html_options
  end

  def placeholder_image_tag(srcset: [3360], sizes: '100vw', aspect_ratio: nil, html_options: {})
    return '' unless @photoblog.placeholder_processed?
    src, srcset = @photoblog.placeholder_srcset(srcset: srcset, opts: { aspect_ratio: aspect_ratio })
    html_options.reverse_merge!({
      srcset: srcset,
      src: src,
      sizes: sizes,
      width: @photoblog.placeholder.metadata[:width],
      height: aspect_ratio.present? ? @photoblog.placeholder_height_from_aspect_ratio(aspect_ratio) : @photoblog.placeholder.metadata[:height],
      alt: '',
      loading: 'eager'
    }.compact)
    content_tag :img, nil, html_options
  end

  def inline_svg(icon, class_name: '', aria_hidden: true)
    render partial: "partials/svg/#{icon.to_s}", locals: { class_name: "#{class_name} #{class_name}--#{icon}".strip, aria_hidden: aria_hidden }
  end

  # The exact query, digested. The cached fragments show the query as typed, so
  # two queries may only share a fragment if they're the same string.
  def search_query_cache_key(query)
    Digest::SHA256.hexdigest(query.to_s)
  end

  def css_placeholder_background(photo)
    svg_uri = photo&.blurhash_svg_data_uri
    if svg_uri.present?
      "--placeholder:url('#{svg_uri}');"
    else
      ''
    end
  end
end
