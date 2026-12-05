# frozen_string_literal: true

# CSRF protection is off in the test environment. Tests that check it, or
# check that pages set no cookie, turn it on for the block.
module ForgeryProtectionHelper
  def with_forgery_protection
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end
end
