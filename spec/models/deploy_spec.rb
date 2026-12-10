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

    it('tells the Deploys page that the push changed') do
      expect { Deploy.booted(sha, at: Time.utc(2026, 12, 7, 18, 22, 5)) }.to(have_broadcasted_to('deploys').with('sha' => sha))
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
      push('1', start, test_result: 'failure', deploy_result: 'skipped')
      push('2', start + 1.day)
      push('3', start + 2.days, live_at: start + 2.days + 5.minutes, canary_result: 'pass')
      push('4', start + 3.days, live_at: start + 3.days + 4.minutes, deploy_result: 'failure', canary_result: 'fail')
      push('5', start + 3.days + 20.minutes, live_at: start + 3.days + 25.minutes, canary_result: 'pass')
      Deploy.booted('6' * 40, at: start + 4.days)
    end

    it('counts pushes and held pushes, leaving out a task that booted before CI reported') do
      expect(Deploy.summary).to(eq(since: start, pushes: 5, held: 1))
    end

    it('has nothing to count before the first push') do
      Deploy.delete_all

      expect(Deploy.summary).to(eq(since: nil, pushes: 0, held: 0))
    end
  end

  describe('.recent') do
    it("leaves each push's steps and summaries out of the list, so listing 1,000 pushes stays small") do
      Deploy.create!(sha: sha, pushed_at: Time.current, jobs: { 'test' => { 'id' => 1, 'steps' => [] } }, summaries: { 'test' => '584 examples, 0 failures' })

      listed = Deploy.recent.first

      expect(listed.sha).to(eq(sha))
      expect(listed.has_attribute?(:jobs)).to(be(false))
      expect(listed.has_attribute?(:summaries)).to(be(false))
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

    it('is checking while the scan or the tests are still running, then deploying once both passed') do
      expect(status(pushed_at: Time.current)).to(eq('checking'))
      expect(status(scan_result: 'success', pushed_at: Time.current)).to(eq('checking'))
      expect(status(passed)).to(eq('deploying'))
    end
  end
end
