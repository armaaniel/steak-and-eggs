require 'rails_helper'

RSpec.describe('Autoscale runs', type: :request) do
  let(:run_id) { SecureRandom.uuid }
  let(:headers) { { 'Synthetic-Key' => 'test-key', 'CONTENT_TYPE' => 'application/json' } }
  let(:payload) do
    { run_id: run_id,
      label: 'request-count trigger',
      started_at: '2026-11-29T17:20:00Z',
      ended_at: '2026-11-29T17:38:03Z',
      stages: { start_rate: 50, stages: [{ target: 50, seconds: 120 }, { target: 1500, seconds: 300 }] },
      summary: { requests: 159_878, failed: 1971 },
      minutes: [{ at: '2026-11-29T17:21:00Z', served: 50.0, healthy: 1, healthy_max: 1 }],
      events: [{ at: '2026-11-29T17:26:30Z', kind: 'kill', task: 'abf35e6d' }] }
  end

  before do
    allow(ENV).to(receive(:[]).and_call_original)
    allow(ENV).to(receive(:[]).with('SYNTHETIC_KEY').and_return('test-key'))
  end

  def post_run(body, request_headers = headers)
    post('/autoscale_runs', params: body.to_json, headers: request_headers)
  end

  it('stores a run with its minutes and events') do
    post_run(payload)

    expect(response).to(have_http_status(201))
    run = AutoscaleRun.find_by(run_id: run_id)
    expect(run.label).to(eq('request-count trigger'))
    expect(run.started_at).to(eq(Time.utc(2026, 11, 29, 17, 20)))
    expect(run.minutes).to(eq([{ 'at' => '2026-11-29T17:21:00Z', 'served' => 50.0, 'healthy' => 1, 'healthy_max' => 1 }]))
    expect(run.kills).to(eq(1))
    expect(run.cpu_points).to(eq([]))
  end

  it('replaces a run that is imported again') do
    post_run(payload)
    post_run(payload.merge(label: 'renamed', events: []))

    expect(AutoscaleRun.where(run_id: run_id).pluck(:label)).to(eq(['renamed']))
    expect(AutoscaleRun.find_by(run_id: run_id).kills).to(eq(0))
  end

  it('refuses a request without the synthetic key') do
    post_run(payload, { 'CONTENT_TYPE' => 'application/json' })

    expect(response).to(have_http_status(403))
    expect(AutoscaleRun.count).to(eq(0))
  end

  it('rejects a run without minutes, a label or a real run id') do
    post_run(payload.merge(minutes: []))
    expect(response).to(have_http_status(400))

    post_run(payload.merge(label: ''))
    expect(response).to(have_http_status(400))

    post_run(payload.merge(run_id: 'run-1'))
    expect(response).to(have_http_status(400))

    post_run(payload.merge(started_at: 'yesterday'))
    expect(response).to(have_http_status(400))

    expect(AutoscaleRun.count).to(eq(0))
  end

  it('rejects more rows than a run can have') do
    post_run(payload.merge(cpu_points: Array.new(2001) { { at: '2026-11-29T17:21:00Z', max: 1.0 } }))

    expect(response).to(have_http_status(413))
  end
end
