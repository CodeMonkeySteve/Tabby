# frozen_string_literal: true

require 'rails_helper'

RSpec.describe "Mission Control – Jobs" do
  around do |example|
    OmniAuth.config.test_mode = true
    example.run
  ensure
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth.delete(:google_oauth2)
  end

  def sign_in_as(user)
    delete '/signout'
    OmniAuth.config.mock_auth[:google_oauth2] =
      OmniAuth::AuthHash.new(provider: 'google_oauth2', uid: user.id, info: { name: user.name, email: user.email })
    get '/auth/google_oauth2/callback'
  end

  it "is only for admins" do
    get '/jobs'
    expect(response).to redirect_to '/signin'

    sign_in_as create(:user)
    get '/jobs'
    expect(response).to have_http_status :not_found
    get '/s'
    expect(response.parsed_body.at_css("a[href='/jobs']")).to be_nil

    sign_in_as create(:user, admin: true)
    get '/jobs'
    expect(response).to have_http_status(:redirect).or have_http_status(:ok)
    follow_redirect! while response.redirect?
    expect(response).to have_http_status :ok
    get '/s'
    expect(response.parsed_body.at_css("a[href='/jobs']")).to be_present
  end
end
