class DenaliSchema < GraphQL::Schema
  max_depth 10
  max_complexity 300
  # Stops an oversized query while it's being parsed, before the limits above apply.
  max_query_string_tokens 5_000
  disable_introspection_entry_points unless Rails.env.development?
  query(Types::QueryType)
  mutation(Types::MutationType)
end
