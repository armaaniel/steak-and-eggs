require 'rails_helper'

RSpec.describe('Concurrency runs', type: :request) do
  let(:run_id) { SecureRandom.uuid }
  let(:headers) { { 'Synthetic-Key' => 'test-key', 'CONTENT_TYPE' => 'application/json' } }
  let(:buy) { { 'request_id' => SecureRandom.uuid, 'status' => 201, 'sent_at' => 1_000, 'received_at' => 1_040 } }
  let(:sell) { { 'request_id' => SecureRandom.uuid, 'status' => 402, 'sent_at' => 2_000, 'received_at' => 2_030 } }
  let(:payload) do
    { run_id: run_id, symbol: 'AAPL', shares: 1, price: '355.1', price_after: '355.1', deposit: '355.1', username: 'cc_abc',
      started_at: '2026-12-01T03:00:00.000Z', ended_at: '2026-12-01T03:00:05.000Z',
      funded: { balance: '355.1' }, after_buys: { balance: '0.0', shares: 1, ledger: { balance: '0.0' } },
      after_sells: { balance: '355.1', shares: 0, ledger: { balance: '355.1' } }, buys: [buy], sells: [sell] }
  end

  before do
    allow(ENV).to(receive(:[]).and_call_original)
    allow(ENV).to(receive(:[]).with('SYNTHETIC_KEY').and_return('test-key'))
  end

  def trace_for(order, endpoint)
    Trace.create!(endpoint: endpoint, status: order['status'], duration: 40.0, source: 'concurrency', run_id: run_id,
                  request_id: order['request_id'], created_at: Time.utc(2026, 12, 1, 3, 0, 1),
                  spans: [{ 'name' => 'User Load', 'category' => 'sql', 'start' => 5.0, 'duration' => 10.0, 'sql' => 'SELECT 1 FOR UPDATE' },
                          { 'name' => 'COMMIT', 'category' => 'sql', 'start' => 30.0, 'duration' => 1.0 }])
  end

  def post_run(body = payload, request_headers = headers)
    post('/concurrency_runs', params: body.to_json, headers: request_headers)
  end

  it('stores each order with its timing from its trace') do
    trace = trace_for(buy, 'POST /stocks/AAPL/buy')
    trace_for(sell, 'POST /stocks/AAPL/sell')

    post_run

    expect(response).to(have_http_status(201))
    run = ConcurrencyRun.find_by(run_id: run_id)
    expect(run.orders.first).to(include('side' => 'buy', 'status' => 201, 'trace_id' => trace.id, 'lock_wait_ms' => 10.0, 'lock_hold_ms' => 15.0))
    expect(run.readings['after_buys']).to(include('balance' => '0.0'))
  end

  it('says how many traces are missing, so the import can wait for them') do
    trace_for(buy, 'POST /stocks/AAPL/buy')

    post_run

    expect(response).to(have_http_status(422))
    expect(JSON.parse(response.body)).to(eq({ 'missing' => 1 }))
    expect(ConcurrencyRun.count).to(eq(0))
  end

  it('refuses a request without the synthetic key') do
    post_run(payload, { 'CONTENT_TYPE' => 'application/json' })

    expect(response).to(have_http_status(403))
  end

  it('rejects a run without a real run id or request ids') do
    post_run(payload.merge(run_id: 'nope'))
    expect(response).to(have_http_status(400))

    post_run(payload.merge(buys: [{ 'request_id' => 'nope' }]))
    expect(response).to(have_http_status(400))
  end
end
