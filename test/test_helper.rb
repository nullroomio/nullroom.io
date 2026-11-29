# COVERAGE=1 bin/rails test measures which lines the tests run and fails the
# run below the minimum. It has to start before the app loads. The minimum sits
# just under today's coverage, so raise it as tests are added.
if ENV["COVERAGE"]
  require "simplecov"
  SimpleCov.start "rails" do
    coverage :line, minimum: 95
  end
end

ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...
  end
end
