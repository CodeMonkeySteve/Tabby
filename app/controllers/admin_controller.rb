# frozen_string_literal: true

# The base of the admin pages, e.g. Mission Control – Jobs, which only admins can see
class AdminController < ApplicationController
  before_action :authorize_admin!

private

  # hides the pages from other users
  def authorize_admin!
    raise ActionController::RoutingError, 'Not Found' unless current_user&.admin?
  end
end
