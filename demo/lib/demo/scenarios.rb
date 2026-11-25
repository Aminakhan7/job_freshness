# frozen_string_literal: true

module Demo
  # Runs scenarios A-H against the real ActiveJob + Sidekiq adapter.
  #
  # fake mode (default): Sidekiq::Testing keeps jobs in memory as JSON; execution goes
  #   through Sidekiq::ActiveJob::Wrapper -> ActiveJob::Base.execute. No Redis needed.
  # real mode (JF_DEMO_REDIS_URL set): jobs go to that Redis and a separately started
  #   `bundle exec sidekiq` worker executes them. Jobs are scheduled a few seconds ahead
  #   so the scenario can change the order before the worker picks them up.
  class Scenarios
    IDS = %w[A B C D E F G H].freeze
    REAL_DELAY = 3 # seconds
    REAL_TIMEOUT = 45 # seconds

    def initialize(real:)
      @real = real
      @results = []
    end

    def run(ids)
      ids = ids.map(&:upcase)
      ids = IDS if ids.empty? || ids == ["ALL"]
      unknown = ids - IDS
      raise ArgumentError, "unknown scenario(s): #{unknown.join(', ')} (valid: #{IDS.join(' ')} or all)" if unknown.any?

      puts "JobFreshness demo - #{@real ? 'REAL Sidekiq + Redis' : 'Sidekiq::Testing fake mode (no Redis)'}"
      ids.each { |id| run_scenario(id) }
      summary
      @results.all? { |r| r[:passed] } ? 0 : 1
    end

    private

    # ---- scenarios ---------------------------------------------------------------

    def scenario_a
      order = new_order
      enqueue(OrderConfirmationJob, order)
      execute_all(expected_events: 1)
      check "Fresh job", "job executes",
            "executed" => executions == 1, "decision fresh" => statuses == ["fresh/perform"]
    end

    def scenario_b
      order = new_order
      enqueue(OrderConfirmationJob, order)
      order.update!(status: "cancelled")
      execute_all(expected_events: 1)
      check "Stale job (status cancelled after enqueue)", "job skipped",
            "not executed" => executions.zero?, "decision stale/skip" => statuses == ["stale/skip"],
            "changed: status" => FreshnessEvent.last&.changed_attrs == "status"
    end

    def scenario_c
      order = new_order
      enqueue(OrderConfirmationJob, order)
      order.update!(notes: "Leave at the front desk", customer_email: "changed@example.test")
      execute_all(expected_events: 1)
      check "Unwatched change (notes/email)", "job executes",
            "executed" => executions == 1, "decision fresh" => statuses == ["fresh/perform"]
    end

    def scenario_d
      configure(mode: :monitor) do
        order = new_order
        enqueue(OrderConfirmationJob, order)
        order.update!(status: "cancelled")
        execute_all(expected_events: 1)
      end
      check "Monitor mode", "stale event recorded, job still executes",
            "executed" => executions == 1, "decision stale/perform (monitor)" => statuses == ["stale/perform"],
            "mode recorded" => FreshnessEvent.last&.mode == "monitor"
    end

    def scenario_e
      order = new_order
      enqueue(OrderConfirmationJob, order, simulate_failure: true)
      original = queued_metadata.first unless @real
      execute_first_attempt
      retried = queued_metadata.first unless @real
      order.update!(status: "cancelled")
      execute_all(expected_events: 2)
      checks = {
        "attempt 1 fresh then failed" => statuses.first == "fresh/perform",
        "retry (attempt 2) stale/skip" => statuses.last == "stale/skip" &&
          FreshnessEvent.last&.executions == 2,
        "never executed" => executions.zero?
      }
      checks["snapshot identical in retry payload"] = original.present? && original == retried unless @real
      check "Retry keeps original snapshot", "retry skipped as stale", checks
    end

    def scenario_f
      order = new_order
      enqueue(OrderConfirmationJob, order)
      order.destroy!
      execute_all(expected_events: 1)
      check "Deleted record", "enforce mode discards the job (record_missing), nothing executes",
            "not executed" => executions.zero?, "decision record_missing/skip" => statuses == ["record_missing/skip"]
    end

    def scenario_g
      order = new_order
      enqueue(OrderFulfillmentJob, order)
      order.update!(payment_status: "refunded")
      execute_all(expected_events: 1)
      check "Multiple attributes (status, payment_status)", "stale detected on payment_status",
            "not executed" => executions.zero?, "decision stale/skip" => statuses == ["stale/skip"],
            "changed: payment_status" => FreshnessEvent.last&.changed_attrs == "payment_status"
    end

    def scenario_h
      configure(enabled: false) do
        order = new_order
        enqueue(OrderConfirmationJob, order)
        order.update!(status: "cancelled")
        execute_all(expected_events: 0)
      end
      check "Disabled mode", "normal ActiveJob behaviour (executes, no freshness events)",
            "executed" => executions == 1, "no decisions recorded" => FreshnessEvent.none?
    end

    # ---- helpers -----------------------------------------------------------------

    def run_scenario(id)
      reset!
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = send(:"scenario_#{id.downcase}")
      result[:id] = id
      result[:ms] = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      @results << result
      print_result(result)
    rescue StandardError => e
      @results << { id: id, title: "(crashed)", passed: false }
      puts "\n[#{id}] CRASHED: #{e.class}: #{e.message}"
      puts e.backtrace.first(5).map { |l| "    #{l}" }
    end

    def reset!
      ExecutionLog.delete_all
      FreshnessEvent.delete_all
      Order.delete_all
      Sidekiq::Job.clear_all unless @real
    end

    def configure(mode: nil, enabled: nil)
      config = JobFreshness.configuration
      previous = [config.mode, config.enabled]
      if @real
        puts "  NOTE: real mode - the worker uses its own env (JOB_FRESHNESS_MODE / JOB_FRESHNESS_ENABLED)."
      end
      config.mode = mode if mode
      config.enabled = enabled unless enabled.nil?
      yield
    ensure
      config.mode, config.enabled = previous
    end

    def new_order
      Order.create!(status: "confirmed", payment_status: "paid",
                    customer_email: "customer-#{SecureRandom.hex(3)}@example.test", notes: "Synthetic demo order")
    end

    def enqueue(job_class, *args, **kwargs)
      target = @real ? job_class.set(wait: REAL_DELAY) : job_class
      target.perform_later(*args, **kwargs)
    end

    def queued_metadata
      Sidekiq::ActiveJob::Wrapper.jobs.map { |job| job["args"].first["job_freshness"] }
    end

    def execute_first_attempt
      return Sidekiq::ActiveJob::Wrapper.perform_one unless @real

      wait_for("first attempt") { FreshnessEvent.exists? }
    end

    def execute_all(expected_events:)
      return Sidekiq::ActiveJob::Wrapper.drain unless @real

      if expected_events.zero?
        wait_for("execution") { ExecutionLog.exists? }
      else
        wait_for("#{expected_events} decision(s)") { FreshnessEvent.count >= expected_events }
      end
      sleep 0.5 # let the worker finish writing
    end

    def wait_for(label)
      deadline = Time.now + REAL_TIMEOUT
      until yield
        raise "timed out after #{REAL_TIMEOUT}s waiting for #{label} - is `bundle exec sidekiq` running?" if Time.now > deadline

        sleep 0.25
      end
    end

    def executions = ExecutionLog.count

    def statuses = FreshnessEvent.order(:id).map { |e| "#{e.status}/#{e.action}" }

    def check(title, expected, checks)
      { title: title, expected: expected, checks: checks, passed: checks.values.all?,
        observed: "executions=#{executions} decisions=#{statuses.inspect}" }
    end

    def print_result(result)
      puts "\n[#{result[:id]}] #{result[:title]} - #{result[:passed] ? 'PASS' : 'FAIL'} (#{result[:ms]} ms)"
      puts "    expected: #{result[:expected]}"
      puts "    observed: #{result[:observed]}"
      result[:checks].each { |name, ok| puts "      #{ok ? '[x]' : '[ ]'} #{name}" }
    end

    def summary
      passed = @results.count { |r| r[:passed] }
      puts "\n#{passed}/#{@results.size} scenarios passed"
    end
  end
end
