# frozen_string_literal: true

source 'https://rubygems.org'
ruby '3.4.13'

gem 'benchmark'
gem 'ostruct'
gem 'mutex_m'

# core
gem 'rails'
gem 'kreds'
gem 'falcon'
gem 'bootsnap', require: false
gem 'lograge'
gem 'solid_cable'
gem 'solid_queue'
gem 'mission_control-jobs'

# database
gem 'pg'
gem 'online_migrations'
gem 'torque-postgresql'
gem 'passive_columns'
gem 'activerecord_cursor_paginate'
gem 'email_validator'
gem 'normalizr'
gem 'friendly_id'

# file attachments
gem 'shrine'
gem 'marcel'
gem 'fastimage'

# authentication / authorization
gem 'omniauth-google-oauth2', github: 'zquestz/omniauth-google-oauth2'  # https://github.com/zquestz/omniauth-google-oauth2/pull/464
gem 'omniauth-rails_csrf_protection'
gem 'cancancan'

# assets
gem 'importmap-rails'
gem 'turbo-rails'
gem 'stimulus-rails'
gem 'haml-rails'
gem 'sass-rails'
gem 'bootstrap'
gem 'terser'
# gem 'turbo-rails'
# gem 'turbo_power'

# import
gem 'nodo'
gem 'faraday-follow_redirects'
gem 'retriable'

group :development do
  gem 'brakeman', require: false
  gem 'bundler-audit', require: false
  gem 'ruby_audit', require: false
end

group :development, :test do
  gem 'awesome_print'
  gem 'factory_bot_rails'
end

group :test do
  gem 'faker'
  gem 'rails-controller-testing'
  gem 'rspec-collection_matchers'
  gem 'rspec-rails'
  gem 'rubocop-factory_bot'
  gem 'rubocop-rails'
  gem 'rubocop-rake'
  gem 'rubocop-rspec'
  gem 'rubocop-rspec_rails'
  gem 'webmock', require: nil
end
