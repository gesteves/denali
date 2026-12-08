# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  # OAuth authorization codes and verifiers, and Meta's signed deauthorize/delete requests. The
  # exact names: as partial matches, :code also hid postal codes and park codes, and :auth authors.
  /\Acode\z/, :verifier, :signed_request,
  # Web push subscription keys
  /\Aauth\z/, :p256dh
]
