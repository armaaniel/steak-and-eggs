require 'rails_helper'

RSpec.describe(AutoscaleRun) do
  let(:started_at) { Time.utc(2026, 11, 29, 20, 45) }
  let(:stages) do
    { 'start_rate' => 50,
      'stages' => [{ 'target' => 50, 'seconds' => 120 }, { 'target' => 1500, 'seconds' => 300 }, { 'target' => 1500, 'seconds' => 600 }, { 'target' => 0, 'seconds' => 60 }] }
  end

  def minute(hour_minute, served, healthy, healthy_max = healthy)
    hour, minute = hour_minute.split(':').map(&:to_i)
    { 'at' => Time.utc(2026, 11, 29, hour, minute).iso8601, 'served' => served, 'healthy' => healthy, 'healthy_max' => healthy_max }
  end

  def scale(at, desired)
    { 'at' => at.iso8601, 'kind' => 'scale', 'desired' => desired, 'policy' => 'burst' }
  end

  def build_run(minutes:, events: [])
    AutoscaleRun.new(run_id: SecureRandom.uuid, label: 'test', started_at: started_at, ended_at: started_at + 1080,
                     stages: stages, summary: { 'requests' => 752_104, 'failed' => 0 }, minutes: minutes, events: events)
  end

  let(:minutes) do
    [minute('20:46', 50.0, 1), minute('20:47', 132.6, 1), minute('20:48', 160.8, 1), minute('20:49', 156.0, 1),
     minute('20:50', 236.2, 1, 2), minute('20:56', 1480.5, 8), minute('20:59', 1509.2, 12), minute('21:10', 0.0, 1, 12)]
  end

  describe('#offered_at') do
    it('follows the ramp, and is nothing before the run starts') do
      run = build_run(minutes: minutes)

      expect(run.offered_at(started_at - 10)).to(eq(0.0))
      expect(run.offered_at(started_at + 60)).to(eq(50.0))
      expect(run.offered_at(started_at + 270)).to(eq(775.0))
      expect(run.offered_at(started_at + 500)).to(eq(1500.0))
    end
  end

  describe('#saturated_at') do
    it('is when the offered load passed what one task served, ignoring minutes where a second task joined') do
      run = build_run(minutes: minutes)

      expect(run.one_task_capacity).to(eq(160.8))
      expect(run.saturated_at).to(be_within(0.01).of(started_at + 120 + (110.8 / 1450 * 300)))
    end

    it('ignores a minute where a killed task and its replacement both served') do
      swap = minute('20:51', 236.4, 1).merge('unhealthy' => 1, 'elb_5xx' => 361)
      run = build_run(minutes: minutes.first(4) + [swap])

      expect(run.one_task_capacity).to(eq(160.8))
    end
  end

  describe('headline numbers') do
    it('times the first scale-out and full capacity from saturation') do
      run = build_run(minutes: minutes, events: [scale(Time.utc(2026, 11, 29, 20, 50, 9), 2), scale(Time.utc(2026, 11, 29, 20, 52, 14), 4)])

      expect(run.first_scale_out_at).to(eq(Time.utc(2026, 11, 29, 20, 50, 9)))
      expect(run.seconds_to_first_scale_out).to(eq(166))
      expect(run.full_capacity_at).to(eq(Time.utc(2026, 11, 29, 20, 59)))
      expect(run.seconds_to_full_capacity).to(eq(697))
      expect(run.max_tasks).to(eq(12))
      expect(run.peak).to(eq(1500))
    end

    it('counts the most tasks only while the run was going, not a deploy or scale-out afterwards') do
      run = build_run(minutes: minutes + [minute('21:20', 0.0, 12, 22)])

      expect(run.max_tasks).to(eq(12))
    end

    it('leaves the times empty for a run that never scaled or never reached the peak') do
      run = build_run(minutes: minutes.first(4))

      expect(run.seconds_to_first_scale_out).to(be_nil)
      expect(run.seconds_to_full_capacity).to(be_nil)
    end

    it('steps through each scale-out while the run was going, skipping scale-ins and anything afterwards') do
      events = [scale(Time.utc(2026, 11, 29, 20, 50, 9), 2), scale(Time.utc(2026, 11, 29, 20, 52, 14), 4),
                scale(Time.utc(2026, 11, 29, 20, 55, 9), 3), scale(Time.utc(2026, 11, 29, 20, 55, 9), 8),
                scale(Time.utc(2026, 11, 29, 20, 58, 9), 12), scale(Time.utc(2026, 11, 29, 21, 30), 13)]
      run = build_run(minutes: minutes, events: events)

      expect(run.step_tasks).to(eq([2, 4, 8, 12]))
      expect(run.step_gaps).to(eq([125, 175, 180]))
      expect(run.seconds_between_steps).to(eq(175))
    end

    it('splits each scale-out into scheduling, starting, completing and waiting for the next decision') do
      decided = Time.utc(2026, 11, 29, 20, 50, 9)
      timed = scale(decided, 2).merge('tasks_created_at' => (decided + 8).iso8601, 'tasks_running_at' => (decided + 41).iso8601, 'ended_at' => (decided + 66).iso8601)
      run = build_run(minutes: minutes, events: [timed, scale(decided + 70, 4)])

      expect(run.steps.first).to(eq({ tasks: 2, at: decided, scheduling_seconds: 8, starting_seconds: 33, completing_seconds: 25, waiting_seconds: 4, running_from_logs: false }))
      expect(run.steps.last).to(include(tasks: 4, scheduling_seconds: nil, starting_seconds: nil, completing_seconds: nil, waiting_seconds: nil))
    end

    it("says when a step's running time came from the first log line") do
      decided = Time.utc(2026, 11, 29, 20, 50, 9)
      recovered = scale(decided, 2).merge('tasks_created_at' => (decided + 7).iso8601, 'tasks_running_at' => (decided + 40).iso8601,
                                          'ended_at' => (decided + 65).iso8601, 'running_from_logs' => true)

      expect(build_run(minutes: minutes, events: [recovered]).steps.first).to(include(starting_seconds: 33, running_from_logs: true))
    end

    it('takes the middle of an even number of step gaps, and has none for a run that scaled once') do
      even = build_run(minutes: minutes, events: [scale(started_at + 200, 2), scale(started_at + 300, 4), scale(started_at + 480, 8)])
      once = build_run(minutes: minutes, events: [scale(started_at + 200, 2)])

      expect(even.seconds_between_steps).to(eq(140))
      expect(once.step_gaps).to(eq([]))
      expect(once.seconds_between_steps).to(be_nil)
    end

    it('splits the requests k6 scheduled into served, failed and never sent') do
      run = build_run(minutes: minutes)
      run.summary = { 'requests' => 424_207, 'failed' => 2793, 'dropped' => 759_292 }

      expect(run.served_requests).to(eq(421_414))
      expect(run.offered_requests).to(eq(1_183_499))
    end

    it('counts health check kills but not a scale-in back to one task') do
      events = [scale(Time.utc(2026, 11, 29, 21, 20), 1),
                { 'at' => Time.utc(2026, 11, 29, 20, 52).iso8601, 'kind' => 'kill', 'task' => 'abf35e6d' }]
      run = build_run(minutes: minutes, events: events)

      expect(run.kills).to(eq(1))
      expect(run.first_scale_out_at).to(be_nil)
    end
  end
end
