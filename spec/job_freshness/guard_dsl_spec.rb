# frozen_string_literal: true

RSpec.describe JobFreshness::Guard, "DSL" do
  def define_job(&block)
    Class.new(ActiveJob::Base) do
      include JobFreshness::Guard
      class_eval(&block)
    end
  end

  it "stores a frozen watch definition" do
    job = define_job { watch_changes :status, "payment_status", :status, record_arg: 2 }
    expect(job.job_freshness_watch.attributes).to eq(%w[status payment_status])
    expect(job.job_freshness_watch.record_arg).to eq(2)
    expect(job.job_freshness_watch).to be_frozen
  end

  it "accepts keyword record arguments" do
    expect(define_job { watch_changes :status, record_arg: :order }.job_freshness_watch.record_arg).to eq(:order)
  end

  it "rejects invalid declarations at class definition time", :aggregate_failures do
    expect { define_job { watch_changes } }.to raise_error(JobFreshness::ConfigurationError, /at least one/)
    expect { define_job { watch_changes 123 } }.to raise_error(JobFreshness::ConfigurationError)
    expect { define_job { watch_changes "" } }.to raise_error(JobFreshness::ConfigurationError)
    expect { define_job { watch_changes :status, record_arg: -1 } }.to raise_error(JobFreshness::ConfigurationError)
    expect { define_job { watch_changes :status, record_arg: "0" } }.to raise_error(JobFreshness::ConfigurationError)
  end

  it "can only be included in ActiveJob classes" do
    expect { Class.new { include JobFreshness::Guard } }.to raise_error(JobFreshness::ConfigurationError)
  end

  it "inherits watch definitions and lets subclasses override them without affecting the parent" do
    expect(InheritedJob.job_freshness_watch.attributes).to eq(%w[status])
    expect(OverridingChildJob.job_freshness_watch.attributes).to eq(%w[payment_status])
    expect(BaseGuardedJob.job_freshness_watch.attributes).to eq(%w[status])
  end

  it "registers the perform callback only once when re-included" do
    callbacks = OverridingChildJob._perform_callbacks.select { |cb| cb.filter == :job_freshness_check }
    expect(callbacks.size).to eq(1)
  end
end
