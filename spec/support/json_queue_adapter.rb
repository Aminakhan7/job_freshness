# frozen_string_literal: true

# Minimal queue adapter that stores jobs exactly like a real backend would:
# as JSON text. Execution goes through ActiveJob::Base.execute(JSON.parse(...)),
# i.e. the full serialize -> JSON -> deserialize -> perform_now path.
adapter_parent = defined?(ActiveJob::QueueAdapters::AbstractAdapter) ? ActiveJob::QueueAdapters::AbstractAdapter : Object

class JsonQueueAdapter < adapter_parent
  Entry = Struct.new(:json, :scheduled_at)

  attr_reader :entries

  def initialize
    super
    @entries = []
  end

  # Rails 7.2 consults the adapter; later versions use the per-job class attribute.
  def enqueue_after_transaction_commit? = false

  def enqueue(job) = push(job, nil)

  def enqueue_at(job, timestamp) = push(job, timestamp)

  def enqueue_all(jobs)
    jobs.each do |job|
      push(job, job.scheduled_at&.to_f)
      job.successfully_enqueued = true
    end
    jobs.size
  end

  def clear = @entries.clear

  def size = @entries.size

  def payloads = @entries.map { |entry| JSON.parse(entry.json) }

  # Rewrites the next stored payload (simulates corruption, legacy payloads, ...).
  def mutate_next
    data = JSON.parse(@entries.first.json)
    yield data
    @entries.first.json = JSON.generate(data)
  end

  def perform_next
    entry = @entries.shift
    raise "queue is empty" unless entry

    ActiveJob::Base.execute(JSON.parse(entry.json))
  end

  def drain(limit: 50)
    count = 0
    while @entries.any?
      raise "drain limit exceeded" if (count += 1) > limit

      perform_next
    end
    count
  end

  private

  def push(job, timestamp)
    job.provider_job_id = SecureRandom.uuid
    @entries << Entry.new(JSON.generate(job.serialize), timestamp)
    job
  end
end

QUEUE = JsonQueueAdapter.new
ActiveJob::Base.queue_adapter = QUEUE
