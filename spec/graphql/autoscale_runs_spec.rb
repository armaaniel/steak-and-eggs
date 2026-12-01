require 'rails_helper'

RSpec.describe('autoscale runs over graphql') do
  let(:started_at) { Time.utc(2026, 11, 29, 23, 17) }
  let(:stages) { { 'start_rate' => 50, 'stages' => [{ 'target' => 50, 'seconds' => 120 }, { 'target' => 1500, 'seconds' => 300 }, { 'target' => 1500, 'seconds' => 600 }] } }

  def create_run(run_id:, label:, started_at:, minutes:, events: [], cpu_points: [])
    AutoscaleRun.create!(run_id: run_id, label: label, started_at: started_at, ended_at: started_at + 1080, stages: stages,
                         summary: { 'requests' => 1_055_417, 'failed' => 0, 'dropped' => 128_082 }, minutes: minutes, events: events, cpu_points: cpu_points)
  end

  def execute(query)
    result = SteakAndEggsSchema.execute(query).to_h
    raise(result['errors'].inspect) if result['errors']

    result['data']
  end

  let!(:latest) do
    create_run(run_id: 'a6a1a205-315c-4fdf-ae15-d3fe7dae25e5', label: '10s cpu signal', started_at: started_at,
               minutes: [{ 'at' => '2026-11-29T23:20:00Z', 'served' => 276.4, 'healthy' => 1, 'healthy_max' => 1, 'p99_ms' => 3795.0, 'elb_5xx' => nil },
                         { 'at' => '2026-11-29T23:25:00Z', 'served' => 1500.0, 'healthy' => 8, 'healthy_max' => 8, 'p99_ms' => 90.0 }],
               events: [{ 'at' => '2026-11-29T23:20:22Z', 'kind' => 'scale', 'desired' => 2, 'policy' => 'burst',
                          'tasks_created_at' => '2026-11-29T23:20:31Z', 'tasks_running_at' => '2026-11-29T23:21:03Z', 'ended_at' => '2026-11-29T23:21:27Z' },
                        { 'at' => '2026-11-29T23:22:02Z', 'kind' => 'scale', 'desired' => 4, 'policy' => 'burst' }],
               cpu_points: [{ 'at' => '2026-11-29T23:19:50Z', 'max' => 99.6 }])
  end

  before do
    create_run(run_id: 'b2459bc0-34c4-45e3-aa0d-6d896965e2e2', label: 'request-count trigger', started_at: started_at - 6.hours,
               minutes: [{ 'at' => '2026-11-29T17:22:00Z', 'served' => 150.0, 'healthy' => 1, 'healthy_max' => 1 }],
               events: [{ 'at' => '2026-11-29T17:26:30Z', 'kind' => 'kill', 'task' => 'abf35e6d' }])
  end

  it('lists runs oldest first with the numbers the comparison table needs') do
    runs = execute('{ autoscaleRuns { label kills maxTasks totalRequests failedRequests droppedRequests servedRequests offeredRequests stepTasks stepGaps secondsBetweenSteps secondsToFirstScaleOut secondsToFullCapacity } }')['autoscaleRuns']

    expect(runs.map { |run| run['label'] }).to(eq(['request-count trigger', '10s cpu signal']))
    expect(runs.first).to(include('kills' => 1, 'secondsToFirstScaleOut' => nil, 'secondsToFullCapacity' => nil))
    expect(runs.last).to(include('kills' => 0, 'maxTasks' => 8, 'totalRequests' => 1_055_417, 'failedRequests' => 0))
    expect(runs.last).to(include('droppedRequests' => 128_082, 'servedRequests' => 1_055_417, 'offeredRequests' => 1_183_499))
    expect(runs.last).to(include('stepTasks' => [2, 4], 'stepGaps' => [100], 'secondsBetweenSteps' => 100))
    expect(runs.last['secondsToFirstScaleOut']).to(eq((Time.utc(2026, 11, 29, 23, 20, 22) - latest.saturated_at).round))
  end

  it('returns one run with its minutes, offered load, events and 10s cpu') do
    run = execute(%({ autoscaleRun(runId: "#{latest.run_id}") { label saturatedAt minutes { at offered served healthy p99Ms elb5xx } events { at kind desired policy } cpuPoints { at max } } }))['autoscaleRun']

    expect(run['minutes'].first).to(include('at' => '2026-11-29T23:20:00Z', 'served' => 276.4, 'healthy' => 1, 'p99Ms' => 3795.0, 'elb5xx' => nil))
    expect(run['minutes'].first['offered']).to(eq(latest.offered_at(Time.utc(2026, 11, 29, 23, 20, 30)).round(1)))
    expect(run['events'].first).to(eq({ 'at' => '2026-11-29T23:20:22Z', 'kind' => 'scale', 'desired' => 2, 'policy' => 'burst' }))
    expect(run['cpuPoints']).to(eq([{ 'at' => '2026-11-29T23:19:50Z', 'max' => 99.6 }]))
  end

  it('splits each scale-out into phases') do
    steps = execute(%({ autoscaleRun(runId: "#{latest.run_id}") { steps { tasks at schedulingSeconds startingSeconds completingSeconds waitingSeconds runningFromLogs } } }))['autoscaleRun']['steps']

    expect(steps.first).to(eq({ 'tasks' => 2, 'at' => '2026-11-29T23:20:22Z', 'schedulingSeconds' => 9, 'startingSeconds' => 32, 'completingSeconds' => 24, 'waitingSeconds' => 35, 'runningFromLogs' => false }))
    expect(steps.last).to(include('tasks' => 4, 'startingSeconds' => nil, 'waitingSeconds' => nil))
  end

  it('is null for a run that was never imported') do
    expect(execute('{ autoscaleRun(runId: "00000000-0000-0000-0000-000000000000") { label } }')['autoscaleRun']).to(be_nil)
  end
end
