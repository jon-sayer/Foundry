require "tempfile"

# Checks that Solid Queue really runs jobs: enqueues one, starts a separate bin/jobs
# process for it, and waits for it to finish. If bin/dev is running, its worker may take the
# job first, which proves the same thing. Development only.
# Run with bin/rails queue:smoke_test.
class QueueSmokeTest
  DATABASE = "foundry_development_queue"
  TIMEOUT = 30.seconds

  class Error < StandardError; end

  # Leaves its process ID where the smoke test can find it.
  class Job < ApplicationJob
    def perform(token)
      QueueSmokeTest.marker(token).write(Process.pid.to_s)
    end
  end

  def self.marker(token)
    Rails.root.join("tmp/queue_smoke_test_#{token}")
  end

  def self.run
    new.run
  end

  def initialize
    @token = SecureRandom.hex(8)
    @queue = "smoke_test_#{@token}"
  end

  def run
    ensure_development_queue!

    begin
      job = enqueue
      puts "Enqueued job #{job.id} on #{@queue} in #{DATABASE}"

      start_worker
      wait_until_finished(job)
      puts "Finished by process #{worker_pid} (this process is #{Process.pid})"
    ensure
      clean_up
    end
  end

  private
    def ensure_development_queue!
      return if Rails.env.development? && SolidQueue::Record.connection_db_config.database == DATABASE

      raise Error, "The queue smoke test runs only in development, against #{DATABASE}"
    end

    # Reads the job back from the database, so it fails if Solid Queue did not store it.
    def enqueue
      active_job = Job.set(queue: @queue).perform_later(@token)
      SolidQueue::Job.find_by!(active_job_id: active_job.job_id, queue_name: @queue)
    end

    # Serves only this test's queue, so it never picks up other development jobs.
    def start_worker
      @config = Tempfile.new([ "queue_smoke_test", ".yml" ])
      @config.write({ "workers" => [ { "queues" => @queue, "threads" => 1, "polling_interval" => 0.1 } ] }.to_yaml)
      @config.close

      pid = Process.spawn(Rails.root.join("bin/jobs").to_s, "--config-file", @config.path, "--skip-recurring", pgroup: true)
      @worker = Process.detach(pid)
    end

    def wait_until_finished(job)
      deadline = now + TIMEOUT

      until job.reload.finished?
        raise Error, "The job failed: #{job.failed_execution.message}" if job.failed_execution
        raise Error, "The worker stopped before finishing the job" unless @worker.alive?
        raise Error, "The job did not finish within #{TIMEOUT.inspect}" if now > deadline
        sleep 0.1
      end
    end

    def worker_pid
      pid = self.class.marker(@token).read.to_i
      raise Error, "The job ran in this process, not in a worker" if pid == Process.pid
      pid
    end

    def clean_up
      stop_worker if @worker
      @config&.unlink
      self.class.marker(@token).delete if self.class.marker(@token).exist?
      SolidQueue::Job.where(queue_name: @queue).destroy_all
    end

    def stop_worker
      Process.kill("TERM", @worker.pid) if @worker.alive?
      Process.kill("KILL", -@worker.pid) unless @worker.join(10)
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
end
