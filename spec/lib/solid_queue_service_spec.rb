# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('lib/solid_queue_service')

RSpec.describe SolidQueueService do
  let(:service) { described_class.allocate } # the service's environment isn't used by #run

  it "releases the jobs claimed by its earlier processes before starting, and stops when stopped" do
    # left registered by a process that exited without deregistering, e.g. killed, or timing out during shutdown
    supervisor = SolidQueue::Process.register(kind: 'Supervisor(async)', name: 'supervisor-old', pid: 1)
    worker = SolidQueue::Process.register(kind: 'Worker', name: 'worker-old', pid: 1, supervisor_id: supervisor.id)
    job = SolidQueue::Job.enqueue(CleanUploadCacheJob.new)
    SolidQueue::ReadyExecution.claim('*', 1, worker.id)
    expect(job.reload).to be_claimed
    # the media worker's, which is running
    media_supervisor = SolidQueue::Process.register(kind: 'Supervisor(fork)', name: 'supervisor-media', pid: 2)
    media_worker = SolidQueue::Process.register(kind: 'Worker', name: 'worker-media', pid: 3, supervisor_id: media_supervisor.id)
    media_job = SolidQueue::Job.enqueue(CleanUploadCacheJob.new)
    SolidQueue::ReadyExecution.claim('*', 1, media_worker.id)

    new_supervisor = instance_double(SolidQueue::Supervisor, stop: nil)
    processes_at_start = nil
    allow(SolidQueue::Supervisor).to receive(:start) do
      processes_at_start = SolidQueue::Process.count
      new_supervisor
    end
    Sync do
      task = service.run(nil, nil)
      sleep 0.01 until processes_at_start # the task yields to the reactor during its database queries
      task.stop
    end

    expect(processes_at_start).to eq 2 # released before starting, leaving the media worker's

    expect(job.reload).to be_ready
    expect(media_job.reload).to be_claimed
    expect(SolidQueue::Supervisor).to have_received(:start).with(mode: :async, standalone: false)
    expect(new_supervisor).to have_received(:stop)
  end

  it "waits before failing to start, so Falcon doesn't restart it in a tight loop" do
    stub_const('SolidQueueService::START_FAILURE_DELAY', 0.2)
    allow(SolidQueue::Supervisor).to receive(:start).and_raise(ActiveRecord::ConnectionNotEstablished)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect { Sync { service.run(nil, nil).wait } }.to raise_error ActiveRecord::ConnectionNotEstablished
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be >= 0.2
  end
end
