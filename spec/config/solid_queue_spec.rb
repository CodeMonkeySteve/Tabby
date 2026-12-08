# frozen_string_literal: true

require 'rails_helper'

# config/queue.yml, config/queue_media.yml, and config/recurring.yml, which are only used in production, where an invalid configuration stops the jobs
# process from starting
RSpec.describe "Solid Queue's production configuration" do
  before { allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production')) }

  it "is valid, with a dispatcher, worker, and scheduler for the recurring tasks" do
    config = SolidQueue::Configuration.new(mode: :async, standalone: false)

    expect(config.errors.full_messages).to eq [] if config.invalid?
    expect(config.warnings.full_messages).to eq []
    expect(config.configured_processes.map(&:kind)).to eq %i[dispatcher worker scheduler]
    worker = config.configured_processes.find { it.kind == :worker }
    expect(worker.attributes).to include(queues: 'default', threads: 2)
    scheduler = config.configured_processes.find { it.kind == :scheduler }
    expect(scheduler.attributes[:recurring_tasks].map(&:key)).to eq %w[clean_upload_cache clear_solid_queue_finished_jobs]
  end

  it "has only a worker for the media queue in the media worker's" do
    config = SolidQueue::Configuration.new(config_file: Rails.root.join('config/queue_media.yml'), skip_recurring: true)

    expect(config.errors.full_messages).to eq [] if config.invalid?
    expect(config.configured_processes.map { [it.kind, it.attributes.slice(:queues, :threads)] })
      .to eq [[:worker, { queues: 'media', threads: 1 }]]
  end
end
