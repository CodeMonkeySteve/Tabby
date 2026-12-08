require_relative 'boot'

require 'rails'
require 'active_record/railtie'
require 'action_controller/railtie'
require 'action_view/railtie'
require 'action_cable/engine'
require 'active_job/railtie'  # for turbo_power

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Tabby
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[. assets tasks])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")
    config.active_record.schema_format = :sql

    # Don't generate system test files.
    config.generators.system_tests = nil

    config.time_zone = 'America/Los_Angeles'

    # Development runs jobs in-process, where a restart loses them; production uses Solid Queue
    config.active_job.queue_adapter = :async

    # Mission Control – Jobs (at /jobs) shows Solid Queue, whose tables every environment has, to admins (see AdminController)
    # signed in to the app, rather than through its own HTTP Basic auth
    config.mission_control.jobs.adapters = Set[:solid_queue]
    config.mission_control.jobs.base_controller_class = 'AdminController'
    config.mission_control.jobs.http_basic_auth_enabled = false

    config.app_generators do |g|
      g.orm :active_record
      g.template_engine :haml
      g.integration_tool :rspec
      g.test_framework :rspec, fixture: true
      g.fixture_replacement :factory_bot, dir: 'spec/factories'
    end
  end
end

Dir[File.join(Rails.root, 'lib/**/*_ext.rb')].sort.each { |l| require(l) }
