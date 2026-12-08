# When this process started. A deploy starts every process again, so it's the closest thing to a
# deploy date there is to put in a Last-Modified (see EntriesController#entry_validators).
Rails.application.config.x.booted_at = Time.current
