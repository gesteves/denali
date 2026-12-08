# Run using bin/ci, inside the app's container:
#
#   docker compose run --rm app bin/ci
#
# The same checks .github/workflows/ci.yml runs.

CI.run do
  step "Security: Brakeman code analysis", "bundle exec brakeman --quiet --no-pager --exit-on-warn --exit-on-error"
  step "Lint: ERB templates", "bundle exec erb_lint --lint-all"
  step "Lint: JavaScript and SCSS", "npm run lint"
  step "Tests: RSpec", "bundle exec rspec"
  step "Tests: Vitest", "npm run test:coverage"
end
