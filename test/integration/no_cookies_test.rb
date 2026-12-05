require "test_helper"
require_relative "../support/forgery_protection_helper"

# The privacy page promises that nullroom sets no cookies. CSRF protection is
# what used to set one, so it is turned on here as it is in production.
class NoCookiesTest < ActionDispatch::IntegrationTest
  include ForgeryProtectionHelper

  test "pages set no cookie" do
    with_forgery_protection do
      [ "/", "/privacy", "/faq", "/about" ].each do |path|
        get path

        assert_response :success, path
        assert_nil response.headers["Set-Cookie"], path
      end
    end
  end

  test "pages carry no CSRF token" do
    with_forgery_protection do
      get "/"

      assert_no_match(/csrf-token/, response.body)
    end
  end
end
