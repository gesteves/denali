class GraphqlController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_before_action :domain_redirect
  before_action :set_cors_headers
  # Responses depend on the Authorization header, and Cloudflare's cache key
  # doesn't include it. Never cache them.
  before_action :no_store
  # The endpoint is public and uncacheable, so every query reaches the database
  # (and often Elasticsearch). Authorized clients are trusted and exempt.
  rate_limit to: 300, within: 1.minute, by: -> { client_ip }, only: :execute, unless: :authorized?

  def execute
    variables = ensure_hash(params[:variables])
    query = params[:query]
    operation_name = params[:operationName]
    context = {
      is_authorized: authorized?,
    }
    result = DenaliSchema.execute(query, variables: variables, context: context, operation_name: operation_name)
    render json: result
  rescue JSON::ParserError, ArgumentError
    # Malformed `variables` are the client's mistake, not a server error.
    render json: { errors: [{ message: "Variables must be a JSON object" }] }, status: 400
  rescue StandardError => e
    if Rails.env.development?
      handle_error_in_development(e)
    else
      Rails.logger.error("GraphQL error: #{e.message}")
      render json: { errors: [{ message: "Internal server error" }] }, status: 500
    end
  end

  def options
    render plain: 'OK', status: 200
  end

  private

  def authorized?
    token = ENV['GRAPHQL_AUTH_TOKEN']
    token.present? && ActiveSupport::SecurityUtils.secure_compare(request.headers['Authorization'].to_s, "Bearer #{token}")
  end

  # Handle form data, JSON body, or a blank value
  def ensure_hash(ambiguous_param)
    case ambiguous_param
    when String
      if ambiguous_param.present?
        ensure_hash(JSON.parse(ambiguous_param))
      else
        {}
      end
    when Hash, ActionController::Parameters
      ambiguous_param
    when nil
      {}
    else
      raise ArgumentError, "Unexpected parameter: #{ambiguous_param}"
    end
  end

  def handle_error_in_development(e)
    logger.error e.message
    logger.error e.backtrace.join("\n")

    render json: { error: { message: e.message, backtrace: e.backtrace }, data: {} }, status: 500
  end

  def set_cors_headers
    response.headers['Access-Control-Allow-Origin'] = '*'
    response.headers['Access-Control-Allow-Headers'] = 'x-apollo-tracing, content-type, authorization'
    response.headers['Access-Control-Allow-Methods'] = 'POST'
    response.headers['Access-Control-Max-Age'] = 86400
  end
end
