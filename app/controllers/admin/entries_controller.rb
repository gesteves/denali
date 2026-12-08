class Admin::EntriesController < AdminController
  include TagList

  before_action :set_entry, only: [:show, :edit, :update, :destroy, :publish, :queue, :draft, :crops, :prints, :review_alt_text, :share]
  before_action :get_tags, only: [:new, :edit, :create, :update]
  before_action :load_tags, only: [:tagged]
  before_action :set_redirect_url, if: -> { request.get? }, except: [:photo]

  # GET /admin/entries
  def index
    set_srcset
    @page = params[:page] || 1
    @entries = @photoblog.entries.includes(:blog, photos: [:image_attachment, :image_blob], taggings: :tag).published.page(@page)
    return if redirect_past_last_page(@entries)
    @page_title = 'Published'
    respond_to do |format|
      format.html
    end
  end

  # GET /admin/entries/queued
  def queued
    set_srcset
    @page = params[:page] || 1
    @count = ([@photoblog.publish_schedules_count.presence || 0, 1].max) * 7
    @entries = @photoblog.entries.includes(:blog, blog: :publish_schedules, photos: [:image_attachment, :image_blob], taggings: :tag).queued.page(@page).per(@count)
    return if redirect_past_last_page(@entries)
    @page_title = 'Queued'
    respond_to do |format|
      format.html
    end
  end

  # GET /admin/entries/drafts
  def drafts
    set_srcset
    @page = params[:page] || 1
    @entries = @photoblog.entries.includes(:blog, photos: [:image_attachment, :image_blob], taggings: :tag).drafted.page(@page)
    return if redirect_past_last_page(@entries)
    @page_title = 'Drafts'
    respond_to do |format|
      format.html
    end
  end

  # GET /admin/entries/tagged/film
  def tagged
    set_srcset
    @page = params[:page] || 1
    entries = @photoblog.entries.includes(photos: [:image_attachment, :image_blob], taggings: :tag).tagged_with(@tag_list, any: true).order('entries.created_at DESC')
    @entries = entries.page(@page)
    return if redirect_past_last_page(@entries)
    @page_title = "Entries tagged \"#{@tag_list.first}\""
    @tagged_count = entries.size
    raise ActiveRecord::RecordNotFound if @tags.empty? || @entries.empty?
    respond_to do |format|
      format.html
    end
  end

  def alt_text_review_queue
    set_srcset
    @page = params[:page] || 1
    entries = @photoblog.entries.includes(photos: [:image_attachment, :image_blob])
      .joins(:photos)
      .merge(Photo.needs_alt_text_review)
      .distinct
      .order('entries.created_at DESC')
    @entries_count = entries.reorder(nil).count
    @entries = entries.page(@page)
    return if redirect_past_last_page(@entries)
    @page_title = 'Alt text review'
    respond_to do |format|
      format.html
    end
  end

  def randomly_shareable
    schedule = sidekiq_schedule[params[:schedule_name]]
    raise ActiveRecord::RecordNotFound unless schedule && schedule['class'] == 'RandomShareJob'

    platform = params[:platform]
    raise ActiveRecord::RecordNotFound unless %w[bluesky mastodon threads instagram].include?(platform)

    args = schedule['args'] || []
    tags = Array(args[0])
    platforms = Array(args[1])
    not_shared_in_months = args[2]
    excluded_tags = Array(args[3])

    platform_name = platform.capitalize
    raise ActiveRecord::RecordNotFound unless platforms.include?(platform_name)

    set_srcset
    @page = params[:page] || 1
    not_shared_in = (not_shared_in_months || 12).to_i.months
    @entries = @photoblog.entries
      .eligible_for_random_share(platform: platform_name, tags: tags, excluded_tags: excluded_tags, not_shared_in: not_shared_in)
      .send("by_#{platform}_share_priority")
      .includes(:blog, photos: [:image_attachment, :image_blob], taggings: :tag)
      .page(@page)
    return if redirect_past_last_page(@entries)
    @page_title = "Randomly shareable on #{platform_name}"
    @page_subtitle = schedule['description']
    respond_to do |format|
      format.html
    end
  end

  def unshareable
    set_srcset
    @page = params[:page] || 1
    base_query = @photoblog.entries.published
      .where(post_to_bluesky: false)
      .where(post_to_mastodon: false)
      .where(post_to_threads: false)
      .where(post_to_instagram: false)
      .order(published_at: :desc)
    @entries = base_query.includes(:blog, photos: [:image_attachment, :image_blob], taggings: :tag).page(@page)
    return if redirect_past_last_page(@entries)
    @page_title = 'Unshareable'
    respond_to do |format|
      format.html
    end
  end

  # GET /admin/entries/:id
  def show
    set_srcset
    @page_title = @entry.plain_title
    respond_to do |format|
      format.html
    end
  end

  # GET /admin/entries/new
  def new
    @entry = @photoblog.entries.new
    @entry.status = 'queued'
    @entry.photos.build
    @page_title = 'New entry'

    if ActiveModel::Type::Boolean.new.cast(params[:continue].presence)
      if previous_entry = @photoblog.entries.order('created_at DESC').first
        @entry.title = previous_entry.title
        @entry.slug = previous_entry.slug
        @entry.tag_list = previous_entry.tag_list
      end
    end
  end

  def search
    raise ActionController::RoutingError.new('Not Found') unless @photoblog.has_search?
    set_srcset
    @page = (params[:page] || 1).to_i
    @count = 10
    raise ActiveRecord::RecordNotFound unless Entry.search_page_in_range?(@page, @count)
    @query = string_param(:q)
    @page_title = "Search"

    if @query.present?
      @page_title = "Search results for \"#{@query}\""

      results = Entry.full_search(@query, @page, @count)

      @total_count = results.results.total
      # Preserve Elasticsearch score order by fetching IDs first, then reordering
      hit_ids = results.response.hits.hits.map { |h| h._id.to_i }
      records_by_id = Entry.includes(photos: [:image_attachment, :image_blob], taggings: :tag).where(id: hit_ids).index_by(&:id)
      ordered_records = hit_ids.map { |id| records_by_id[id] }.compact
      @entries = Kaminari.paginate_array(ordered_records, total_count: @total_count).page(@page).per(@count)
    end

    respond_to do |format|
      format.html
    end
  end

  # GET /admin/entries/1/edit
  def edit
    set_edit_form
  end

  # PATCH /admin/entries/1/publish
  def publish
    if @entry.publish
      flash[:success] = 'Your entry was published!'
    else
      flash[:warning] = 'Your entry couldn’t be published…'
    end
    redirect_to admin_entries_path
  end

  # PATCH /admin/entries/1/queue
  def queue
    if @entry.queue
      flash[:success] = 'Your entry was sent to the queue.'
    else
      flash[:warning] = 'Your entry couldn’t be queued…'
    end
    redirect_to queued_admin_entries_path
  end

  # PATCH /admin/entries/1/draft
  def draft
    if @entry.draft
      flash[:success] = 'Your entry was moved to the drafts.'
    else
      flash[:warning] = 'Your entry couldn’t be moved to the drafts…'
    end
    redirect_to drafts_admin_entries_path
  end

  # POST /admin/entries
  def create
    @entry = Entry.new(entry_params)
    @entry.user = current_user
    @entry.blog = @photoblog
    respond_to do |format|
      if @entry.save
        @entry.update_tags
        flash[:success] = "Your entry was saved!"
        format.html { redirect_to new_admin_entry_path(continue: true) }
      else
        # 422 so Turbo renders the form again; it ignores a 200 to a form submission.
        flash.now[:warning] = 'Your entry couldn’t be saved…'
        format.html { render :new, status: :unprocessable_content }
      end
    end
  end

  # PATCH/PUT /admin/entries/1
  def update
    respond_to do |format|
      @entry.modified_at = Time.current if @entry.is_published?
      blob_ids_before = @entry.photos.to_h { |photo| [photo.id, photo.image.blob&.id] }
      if @entry.update(entry_params)
        @entry.update_tags
        # Only photos whose image was replaced need their metadata extracted
        # again; new photos get theirs from Photo's after_create_commit.
        @entry.photos.each do |photo|
          next unless blob_ids_before.key?(photo.id) && blob_ids_before[photo.id] != photo.image.blob&.id
          photo.extract_metadata
          photo.detect_colors
          photo.encode_blurhash
        end
        OpenGraphJob.perform_in(1.minute, @entry.id) if @entry.is_published?
        flash[:success] = 'Your entry has been updated!'
        format.html { redirect_to admin_entry_path(@entry) }
      else
        flash.now[:warning] = 'Your entry couldn’t be updated…'
        set_edit_form
        format.html { render :edit, status: :unprocessable_content }
      end
    end
  end

  # DELETE /admin/entries/1
  def destroy
    @entry.destroy
    respond_to do |format|
      flash[:danger] = 'Your entry was deleted forever.'
      format.html { redirect_to session[:redirect_url] || admin_entries_path }
    end
  end

  def organize_queue
    @srcset = PHOTOS[:admin_queue][:srcset]
    @sizes = PHOTOS[:admin_queue][:sizes].join(', ')
    @entries = @photoblog.entries.includes(photos: [:image_attachment, :image_blob]).queued
    @page_title = 'Organize queue'
    respond_to do |format|
      format.html
    end
  end

  def update_queue
    entry_ids = Array(params[:entry_ids]).map(&:to_i)
    # IDs that aren't in this blog's queue (published or deleted since the page
    # loaded) are skipped rather than crashing the save.
    entries = @photoblog.entries.queued.where(id: entry_ids).index_by(&:id)
    Entry.transaction do
      entry_ids.filter_map { |id| entries[id] }.each.with_index(1) do |entry, position|
        entry.update!(position: position)
      end
    end
    respond_to do |format|
      format.json {
        response = {
          status: 'success',
          message: 'The changes you’ve made to the queue have been saved!'
        }
        render json: response
      }
    end
  end

  def photo
    @entry = Entry.new
    @count = params[:count] || 1
    @entry.photos.build
    request.format = 'html'
    respond_to do |format|
      format.html { render layout: nil }
    end
  end

  def crops
    @page_title = "Crops for “#{@entry.title}”"
    respond_to do |format|
      format.html {
        render
      }
    end
  end

  def prints
    set_srcset
    @page_title = "Print options for “#{@entry.title}”"
    @color_print_sizes = YAML.load_file(Rails.root.join('config/prints.yml'))['color']
    @bw_print_sizes = YAML.load_file(Rails.root.join('config/prints.yml'))['blackandwhite']
    respond_to do |format|
      format.html {
        render
      }
    end
  end

  def share
    raise ActiveRecord::RecordNotFound unless @entry.is_photo?
    set_srcset
    @page_title = "Share “#{@entry.title}”"
    @bluesky_text = @entry.bluesky_caption
    @mastodon_text = @entry.mastodon_caption
    @threads_text = @entry.threads_caption
    @instagram_text = @entry.instagram_caption
    respond_to do |format|
      format.html
    end
  end

  def instagram
    @entry = @photoblog.entries.published.find(params[:id])
    raise ActiveRecord::RecordNotFound unless @entry.is_photo?

    scheduled_at = params[:scheduled_at].present? ? ActiveSupport::TimeZone[@photoblog.time_zone].parse(params[:scheduled_at]) : nil
    scheduled = scheduled_at.present? && scheduled_at > Time.current

    if scheduled
      InstagramJob.perform_at(scheduled_at, @entry.id, params[:text])
      @message = "Your entry will be shared on Instagram at #{scheduled_at.strftime('%B %-d, %Y at %-l:%M %p')}."
    else
      # Instagram makes us wait while it processes every photo, which can take
      # minutes, so the post goes out in the background rather than holding one
      # of Puma's threads for this request.
      InstagramJob.perform_async(@entry.id, params[:text])
      @message = 'Your entry is being shared on Instagram. It may take a few minutes to show up.'
    end

    respond_to do |format|
      format.html {
        flash[:success] = @message
        redirect_to session[:redirect_url] || admin_entry_path(@entry)
      }
      format.turbo_stream {
        render turbo_stream: turbo_stream.prepend("notifications", partial: "admin/shared/notification", locals: { status: "success", message: @message })
      }
      format.json {
        render json: {
          status: 'success',
          message: @message,
          shares_count: @entry.instagram_shares_count,
          last_shared_at: @entry.last_shared_on_instagram_at&.strftime('%B %-d, %Y at %-l:%M %p'),
          scheduled: scheduled
        }
      }
    end
  end

  def instagram_story
    @entry = @photoblog.entries.find(params[:id])
    raise ActiveRecord::RecordNotFound unless @entry.is_photo?

    crop = params[:crop] == 'true'
    scheduled_at = params[:scheduled_at].present? ? ActiveSupport::TimeZone[@photoblog.time_zone].parse(params[:scheduled_at]) : nil
    scheduled = scheduled_at.present? && scheduled_at > Time.current

    if scheduled
      InstagramStoryJob.perform_at(scheduled_at, @entry.id, crop)
      @message = "Your entry will be shared on your Instagram Story at #{scheduled_at.strftime('%B %-d, %Y at %-l:%M %p')}."
    else
      InstagramStoryJob.perform_async(@entry.id, crop)
      @message = 'Your entry was shared on your Instagram Story.'
    end

    respond_to do |format|
      format.html {
        flash[:success] = @message
        redirect_to session[:redirect_url] || admin_entry_path(@entry)
      }
      format.json {
        render json: {
          status: 'success',
          message: @message,
          scheduled: scheduled
        }
      }
    end
  end

  def threads
    @entry = @photoblog.entries.published.find(params[:id])
    raise ActiveRecord::RecordNotFound unless @entry.is_photo?

    scheduled_at = params[:scheduled_at].present? ? ActiveSupport::TimeZone[@photoblog.time_zone].parse(params[:scheduled_at]) : nil
    scheduled = scheduled_at.present? && scheduled_at > Time.current

    if scheduled
      ThreadsJob.perform_at(scheduled_at, @entry.id, params[:text])
      @message = "Your entry will be shared on Threads at #{scheduled_at.strftime('%B %-d, %Y at %-l:%M %p')}."
    else
      # Same as Instagram: Threads processes each photo before it can be posted.
      ThreadsJob.perform_async(@entry.id, params[:text])
      @message = 'Your entry is being shared on Threads. It may take a few minutes to show up.'
    end

    respond_to do |format|
      format.html {
        flash[:success] = @message
        redirect_to session[:redirect_url] || admin_entry_path(@entry)
      }
      format.turbo_stream {
        render turbo_stream: turbo_stream.prepend("notifications", partial: "admin/shared/notification", locals: { status: "success", message: @message })
      }
      format.json {
        render json: {
          status: 'success',
          message: @message,
          shares_count: @entry.threads_shares_count,
          last_shared_at: @entry.last_shared_on_threads_at&.strftime('%B %-d, %Y at %-l:%M %p'),
          scheduled: scheduled
        }
      }
    end
  end

  def mastodon
    @entry = @photoblog.entries.published.find(params[:id])
    raise ActiveRecord::RecordNotFound unless @entry.is_photo?

    scheduled_at = params[:scheduled_at].present? ? ActiveSupport::TimeZone[@photoblog.time_zone].parse(params[:scheduled_at]) : nil
    scheduled = scheduled_at.present? && scheduled_at > Time.current

    if scheduled
      MastodonJob.perform_at(scheduled_at, @entry.id, params[:text])
      @message = "Your entry will be shared on Mastodon at #{scheduled_at.strftime('%B %-d, %Y at %-l:%M %p')}."
    else
      MastodonJob.perform_inline(@entry.id, params[:text])
      @entry.reload
      @message = 'Your entry was shared on Mastodon.'
    end

    respond_to do |format|
      format.html {
        flash[:success] = @message
        redirect_to session[:redirect_url] || admin_entry_path(@entry)
      }
      format.turbo_stream {
        streams = [turbo_stream.prepend("notifications", partial: "admin/shared/notification", locals: { status: "success", message: @message })]
        streams.unshift(turbo_stream.replace("mastodon-stats", partial: "admin/entries/share_stats", locals: { entry: @entry, platform: "mastodon" })) unless scheduled
        render turbo_stream: streams
      }
      format.json {
        render json: {
          status: 'success',
          message: @message,
          shares_count: @entry.mastodon_shares_count,
          last_shared_at: @entry.last_shared_on_mastodon_at&.strftime('%B %-d, %Y at %-l:%M %p'),
          scheduled: scheduled
        }
      }
    end
  end

  def bluesky
    @entry = @photoblog.entries.published.find(params[:id])
    raise ActiveRecord::RecordNotFound unless @entry.is_photo?

    unless Bluesky.valid_post_length?(params[:text].to_s)
      return render_bluesky_error("Your post is empty or longer than #{Bluesky::MAX_POST_LENGTH} characters.")
    end

    scheduled_at = params[:scheduled_at].present? ? ActiveSupport::TimeZone[@photoblog.time_zone].parse(params[:scheduled_at]) : nil
    scheduled = scheduled_at.present? && scheduled_at > Time.current

    if scheduled
      BlueskyJob.perform_at(scheduled_at, @entry.id, params[:text], params[:in_reply_to], params[:quote],
                            Bluesky.new_tid(at: scheduled_at))
      @message = "Your entry will be shared on Bluesky at #{scheduled_at.strftime('%B %-d, %Y at %-l:%M %p')}."
    else
      BlueskyJob.perform_inline(@entry.id, params[:text], params[:in_reply_to], params[:quote],
                                Bluesky.new_tid)
      @entry.reload
      @message = 'Your entry was shared on Bluesky.'
    end

    respond_to do |format|
      format.html {
        flash[:success] = @message
        redirect_to session[:redirect_url] || admin_entry_path(@entry)
      }
      format.turbo_stream {
        streams = [turbo_stream.prepend("notifications", partial: "admin/shared/notification", locals: { status: "success", message: @message })]
        streams.unshift(turbo_stream.replace("bluesky-stats", partial: "admin/entries/share_stats", locals: { entry: @entry, platform: "bluesky" })) unless scheduled
        render turbo_stream: streams
      }
      format.json {
        render json: {
          status: 'success',
          message: @message,
          shares_count: @entry.bluesky_shares_count,
          last_shared_at: @entry.last_shared_on_bluesky_at&.strftime('%B %-d, %Y at %-l:%M %p'),
          scheduled: scheduled
        }
      }
    end
  end

  def sharing_settings
    @entry = @photoblog.entries.find(params[:id])

    if @entry.update(sharing_settings_params)
      @message = 'Sharing settings have been updated.'
      respond_to do |format|
        format.html {
          flash[:success] = @message
          redirect_to session[:redirect_url] || admin_entry_path(@entry)
        }
        format.json {
          render json: {
            status: 'success',
            message: @message,
            settings: {
              post_to_bluesky: @entry.post_to_bluesky,
              post_to_mastodon: @entry.post_to_mastodon,
              post_to_instagram: @entry.post_to_instagram,
              post_to_threads: @entry.post_to_threads
            }
          }
        }
      end
    else
      @message = 'Sharing settings could not be updated.'
      respond_to do |format|
        format.html {
          flash[:warning] = @message
          redirect_to session[:redirect_url] || admin_entry_path(@entry)
        }
        format.json {
          render json: {
            status: 'danger',
            message: @message
          }
        }
      end
    end
  end

  def review_alt_text
    set_srcset
    @page_title = "Review alt text for “#{@entry.title}”"
    respond_to do |format|
      format.html
    end
  end

  private

  # Answers a share request we are refusing, in whichever format asked for it.
  #
  # @param message [String] what to tell the user.
  # @return [void]
  def render_bluesky_error(message)
    respond_to do |format|
      format.html {
        flash[:danger] = message
        redirect_to session[:redirect_url] || admin_entry_path(@entry)
      }
      format.turbo_stream {
        render turbo_stream: turbo_stream.prepend(
          "notifications",
          partial: "admin/shared/notification",
          locals: { status: "danger", message: message }
        ), status: :unprocessable_content
      }
      format.json { render json: { status: 'error', message: message }, status: :unprocessable_content }
    end
  end
    # Use callbacks to share common setup or constraints between actions.
    def set_entry
      @entry = @photoblog.entries.find(params[:id])
    end

    def get_tags
      @tags = ActsAsTaggableOn::Tag.order('taggings_count desc')
    end

    def entry_params
      params.require(:entry).permit(:title, :body, :slug, :status, :tag_list, :post_to_flickr, :post_to_instagram, :post_to_flickr_groups, :post_to_mastodon, :post_to_bluesky, :post_to_threads, :instagram_text, :threads_text, :bluesky_text, :mastodon_text, :show_location, :hide_from_search_engines, :content_warning, :is_sensitive, photos_attributes: [:image, :id, :_destroy, :position, :alt_text, :focal_x, :focal_y, :location, :park_id, :alt_text_needs_review])
    end

    def sharing_settings_params
      params.require(:entry).permit(:post_to_bluesky, :post_to_mastodon, :post_to_instagram, :post_to_threads)
    end

    # url_from drops referers from other hosts, so a link from elsewhere can't
    # turn the post-action redirect into an open redirect.
    def set_redirect_url
      session[:redirect_url] = url_from(request.referer)
    end

    # Shared with a failed update, which renders the same form and used to crash
    # without the image sizes.
    def set_edit_form
      @page_title = "Editing “#{@entry.title_was.presence || @entry.title}”"
      @srcset = PHOTOS[:admin_edit][:srcset]
      @sizes = PHOTOS[:admin_edit][:sizes].join(', ')
    end

    # A list open in a tab refreshes as entries leave it, which can take away the page it's on.
    # Rather than show that page empty, as though the whole list were, go to the last one left.
    # Turbo follows the redirect on a refresh.
    #
    # @param entries [Kaminari::PaginatableArray, ActiveRecord::Relation] the page's entries.
    # @return [Boolean] whether it redirected.
    def redirect_past_last_page(entries)
      return false unless entries.out_of_range? && entries.total_pages.positive?

      last_page = entries.total_pages
      redirect_to url_for(request.path_parameters.merge(page: (last_page if last_page > 1), only_path: true))
      true
    end

    def set_srcset
      @srcset = PHOTOS[:admin_entry][:srcset]
      @sizes = PHOTOS[:admin_entry][:sizes].join(', ')
    end

    def sidekiq_schedule
      @sidekiq_schedule ||= YAML.safe_load(
        ERB.new(File.read(Rails.root.join('config/sidekiq.yml'))).result,
        permitted_classes: [Symbol]
      ).dig(:scheduler, :schedule) || {}
    end
end
