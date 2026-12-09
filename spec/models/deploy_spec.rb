require 'rails_helper'

RSpec.describe(Deploy) do
  let(:sha) { '97113a8c2f4e5b6a7d8e9f0a1b2c3d4e5f6a7b8c' }

  describe('.booted') do
    it('keeps the first boot when more tasks start with the same commit') do
      Deploy.booted(sha, at: Time.utc(2026, 12, 7, 18, 22, 5))
      Deploy.booted(sha, at: Time.utc(2026, 12, 7, 18, 40))

      expect(Deploy.find_by(sha: sha).booted_at).to(eq(Time.utc(2026, 12, 7, 18, 22, 5)))
    end

    it("leaves CI's columns alone when CI reported first") do
      Deploy.report(sha, test_result: 'success', deploy_result: 'success', live_at: Time.utc(2026, 12, 7, 18, 23, 10))
      Deploy.booted(sha, at: Time.utc(2026, 12, 7, 18, 22, 5))

      expect(Deploy.count).to(eq(1))
      expect(Deploy.find_by(sha: sha)).to(have_attributes(test_result: 'success', live_at: Time.utc(2026, 12, 7, 18, 23, 10),
                                                         booted_at: Time.utc(2026, 12, 7, 18, 22, 5)))
    end

    it('does nothing without a commit, as in development and tests') do
      Deploy.booted(nil)
      Deploy.booted('')

      expect(Deploy.count).to(eq(0))
    end

    it("reports a database error instead of stopping the server's boot") do
      allow(Deploy).to(receive(:upsert).and_raise(ActiveRecord::ConnectionNotEstablished))
      allow(Sentry).to(receive(:capture_exception))

      expect { Deploy.booted(sha) }.not_to(raise_error)
      expect(Sentry).to(have_received(:capture_exception))
    end
  end

  describe('.summary') do
    let(:start) { Time.utc(2026, 11, 1, 12) }

    def push(sha, pushed_at, **attributes)
      Deploy.create!({ sha: sha * 40, pushed_at: pushed_at, scan_result: 'success', test_result: 'success', deploy_result: 'success' }.merge(attributes))
    end

    before do
      push('1', start, committed_at: start - 1.minute, test_result: 'failure', deploy_result: 'skipped')
      push('2', start + 1.day, committed_at: start + 1.day - 1.minute)
      push('3', start + 2.days, committed_at: start + 2.days - 1.minute, live_at: start + 2.days + 5.minutes, canary_result: 'pass')
      push('4', start + 3.days, committed_at: start + 3.days - 6.minutes, live_at: start + 3.days + 4.minutes, deploy_result: 'failure', canary_result: 'fail')
      push('5', start + 3.days + 20.minutes, committed_at: start + 3.days + 19.minutes, live_at: start + 3.days + 25.minutes, canary_result: 'pass')
      Deploy.booted('6' * 40, at: start + 4.days)
    end

    it('counts pushes, deploys and held pushes, leaving out a task that booted before CI reported') do
      summary = Deploy.summary(now: start + 14.days)

      expect(summary).to(include(since: start, pushes: 5, deploys: 4, held: 1, per_week: 2.0))
    end

    it('measures lead time from commit to the rollout finishing, only where the rollout was recorded') do
      summary = Deploy.summary(now: start + 14.days)

      expect(summary).to(include(lead_time_measured: 3, lead_time_median: 6.minutes.to_f, lead_time_p90: 10.minutes.to_f))
    end

    it('counts a change failure when the canary failed after the rollout, and recovery as the time to the next pass') do
      summary = Deploy.summary(now: start + 14.days)

      expect(summary).to(include(checked: 3, broken: 1, change_failure_rate: 0.333, recovery_median: 21.minutes.to_f))
    end

    it('has nothing to measure before the first push') do
      Deploy.delete_all

      expect(Deploy.summary).to(include(since: nil, pushes: 0, deploys: 0, per_week: nil, lead_time_median: nil, lead_time_p90: nil,
                                        lead_time_measured: 0, change_failure_rate: nil, recovery_median: nil))
    end
  end

  describe('#status') do
    let(:passed) { { scan_result: 'success', test_result: 'success' } }

    def status(attributes)
      Deploy.new({ sha: sha }.merge(attributes)).status
    end

    it('is held when the scan or the tests did not pass') do
      expect(status(scan_result: 'failure', test_result: 'success', deploy_result: 'skipped')).to(eq('held'))
      expect(status(scan_result: 'success', test_result: 'cancelled', deploy_result: 'skipped')).to(eq('held'))
    end

    it('tells a build that failed from a rollout that never finished') do
      expect(status(passed.merge(deploy_result: 'failure'))).to(eq('build_failed'))
      expect(status(passed.merge(deploy_result: 'failure', deploy_started_at: Time.current))).to(eq('stuck'))
    end

    it('is live once the rollout finishes, then verified or broken by the canary') do
      live = passed.merge(deploy_result: 'success', deploy_started_at: 2.minutes.ago, live_at: Time.current)

      expect(status(live)).to(eq('live'))
      expect(status(live.merge(canary_result: 'pass'))).to(eq('verified'))
      expect(status(live.merge(deploy_result: 'failure', canary_result: 'fail'))).to(eq('broken'))
    end

    it('is deployed when ECS was asked but nothing recorded the rollout, as in the backfilled history') do
      expect(status(passed.merge(deploy_result: 'success'))).to(eq('deployed'))
    end

    it('is not deployed when the deploy job was cancelled after CI passed') do
      expect(status(passed.merge(deploy_result: 'cancelled'))).to(eq('not_deployed'))
    end

    it('is deploying when the new task booted before CI reported') do
      expect(status(booted_at: Time.current)).to(eq('deploying'))
    end
  end
end
