class Admin::TagCustomizationsController < AdminController
  def index
    @tag_customizations = @photoblog.tag_customizations.includes(:tags).sort_by { |tc| tc.tags.map { |t| t.slug.delete('-') }.sort.join }
    @page_title = 'Tags & social media'
    respond_to do |format|
      format.html
    end
  end

  def new
    @tags = ActsAsTaggableOn::Tag.order('taggings_count desc')
    @tag_customization = @photoblog.tag_customizations.new
    @page_title = 'Set up a tag'
  end

  def create
    @tags = ActsAsTaggableOn::Tag.order('taggings_count desc')
    @tag_customization = TagCustomization.new(association_params)
    @tag_customization.blog = @photoblog
    respond_to do |format|
      if @tag_customization.save
        flash[:success] = "Tag settings saved!"
        format.html { redirect_to admin_tag_customizations_path }
      else
        flash[:warning] = 'The tag settings couldn’t be saved…'
        format.html { render :new, status: :unprocessable_content }
      end
    end
  end

  def edit
    @tags = ActsAsTaggableOn::Tag.order('taggings_count desc')
    @tag_customization = @photoblog.tag_customizations.find(params[:id])
    @page_title = 'Edit tag settings'
  end

  def update
    @tags = ActsAsTaggableOn::Tag.order('taggings_count desc')
    @tag_customization = @photoblog.tag_customizations.find(params[:id])
    respond_to do |format|
      if @tag_customization.update(association_params)
        format.html {
          flash[:success] = 'Your changes were saved!'
          redirect_to admin_tag_customizations_path
        }
      else
        format.html {
          flash[:warning] = 'Your changes couldn’t be saved…'
          render :edit, status: :unprocessable_content
        }
      end
    end
  end

  def destroy
    @tag_customization = @photoblog.tag_customizations.find(params[:id])
    @tag_customization.destroy
    respond_to do |format|
      format.html { redirect_to admin_tag_customizations_path }
    end
  end

  private

  def association_params
    params.require(:tag_customization).permit(:flickr_groups, :flickr_albums, :tag_list, :bluesky_hashtags, :mastodon_hashtags, :instagram_hashtags, :threads_topics)
  end
end
