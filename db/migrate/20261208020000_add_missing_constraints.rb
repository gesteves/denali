# Constraints the models assumed but the database didn't enforce.
class AddMissingConstraints < ActiveRecord::Migration[8.1]
  def up
    # References that point at rows that are gone would make the foreign keys fail to validate.
    execute "UPDATE photos SET park_id = NULL WHERE park_id IS NOT NULL AND park_id NOT IN (SELECT id FROM parks)"
    execute "UPDATE blogs SET standard_site_social_account_id = NULL WHERE standard_site_social_account_id IS NOT NULL AND standard_site_social_account_id NOT IN (SELECT id FROM social_accounts)"
    execute "DELETE FROM publish_schedules WHERE blog_id IS NOT NULL AND blog_id NOT IN (SELECT id FROM blogs)"
    execute "DELETE FROM tag_customizations WHERE blog_id IS NOT NULL AND blog_id NOT IN (SELECT id FROM blogs)"

    add_foreign_key :photos, :parks, on_delete: :nullify
    # Disconnecting the Bluesky account the blog publishes to standard.site with left its ID behind.
    add_foreign_key :blogs, :social_accounts, column: :standard_site_social_account_id, on_delete: :nullify
    add_foreign_key :publish_schedules, :blogs
    add_foreign_key :tag_customizations, :blogs

    # A blog that never had a schedule had no count at all, and `nil == 0` is false.
    execute "UPDATE blogs SET publish_schedules_count = (SELECT COUNT(*) FROM publish_schedules WHERE publish_schedules.blog_id = blogs.id)"
    change_column_default :blogs, :publish_schedules_count, from: nil, to: 0
    change_column_null :blogs, :publish_schedules_count, false

    add_check_constraint :publish_schedules, "hour >= 0 AND hour <= 23", name: "publish_schedules_hour_range"
    add_index :publish_schedules, [:blog_id, :hour], unique: true
  end

  def down
    remove_index :publish_schedules, [:blog_id, :hour]
    remove_check_constraint :publish_schedules, name: "publish_schedules_hour_range"

    change_column_null :blogs, :publish_schedules_count, true
    change_column_default :blogs, :publish_schedules_count, from: 0, to: nil

    remove_foreign_key :tag_customizations, :blogs
    remove_foreign_key :publish_schedules, :blogs
    remove_foreign_key :blogs, :social_accounts, column: :standard_site_social_account_id
    remove_foreign_key :photos, :parks
  end
end
