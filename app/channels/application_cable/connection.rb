module ApplicationCable
  # Only the admin subscribes, to refresh its pages as background jobs change
  # entries, so a connection needs the same signed-in session the admin does.
  class Connection < ActionCable::Connection::Base
    identified_by :current_user

    def connect
      self.current_user = find_verified_user
    end

    private

    # Mirrors ApplicationController#current_user, from the session cookie.
    def find_verified_user
      session = cookies.encrypted[Rails.application.config.session_options[:key]]
      user_id = session.is_a?(Hash) ? session['user_id'] : nil
      User.find_by(id: user_id) || reject_unauthorized_connection
    end
  end
end
