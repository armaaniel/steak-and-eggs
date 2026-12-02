require 'rails_helper'

RSpec.describe(ConcurrencyRun) do
  let(:run_id) { SecureRandom.uuid }
  let(:burst_start) { Time.utc(2026, 12, 1, 3, 0, 0) }

  def spans(lock_start:, lock_wait:, release_start:, release: 'COMMIT')
    [{ 'name' => 'StocksController#buy', 'category' => 'app', 'start' => 0.0, 'duration' => 40.0 },
     { 'name' => 'User Load', 'category' => 'sql', 'start' => lock_start, 'duration' => lock_wait,
       'sql' => 'SELECT "users".* FROM "users" WHERE "users"."id" = $1 LIMIT $2 FOR UPDATE' },
     { 'name' => release, 'category' => 'sql', 'start' => release_start, 'duration' => 1.0 }]
  end

  def order(side, status, started_ms:, lock_start:, lock_wait:, hold:)
    { 'side' => side, 'request_id' => SecureRandom.uuid, 'status' => status, 'sent_at' => 0, 'received_at' => 300,
      'started_at' => (burst_start + (started_ms / 1000.0)).iso8601(6), 'lock_requested_ms' => lock_start,
      'lock_wait_ms' => lock_wait, 'lock_hold_ms' => hold, 'server_ms' => 50.0 }
  end

  def build_run(orders)
    described_class.new(run_id: run_id, symbol: 'AAPL', shares: 2, price: '355.10', price_after: '355.10', deposit: '710.20',
                        started_at: burst_start, ended_at: burst_start + 5,
                        readings: { 'funded' => { 'balance' => '710.2', 'shares' => 0 },
                                    'after_buys' => { 'balance' => '0.0', 'shares' => 2, 'ledger' => { 'balance' => '0.0' } },
                                    'after_sells' => { 'balance' => '710.2', 'shares' => 0, 'ledger' => { 'balance' => '710.2' } } },
                        orders: orders)
  end

  describe('.timing') do
    it('places the order on the server clock and ends its hold when the COMMIT is sent') do
      trace = Trace.new(id: 7, endpoint: 'POST /stocks/AAPL/buy', status: 201, duration: 40.0, created_at: burst_start + 0.1,
                        spans: spans(lock_start: 5.0, lock_wait: 12.0, release_start: 30.0))

      expect(described_class.timing(trace)).to(eq({ trace_id: 7, started_at: '2026-12-01T03:00:00.060000Z', server_ms: 40.0,
                                                    lock_requested_ms: 5.0, lock_wait_ms: 12.0, lock_hold_ms: 13.0 }))
    end

    it('keeps only the start for a trace without the lock spans') do
      trace = Trace.new(id: 8, endpoint: 'POST /stocks/AAPL/buy', status: 503, duration: 10.0, created_at: burst_start, spans: [])

      expect(described_class.timing(trace).keys).to(eq(%i[trace_id started_at server_ms]))
    end
  end

  describe('#bursts') do
    it('counts the burst, checks the ledger and lists orders in lock order with the balance each one saw') do
      run = build_run([order('buy', 402, started_ms: 0, lock_start: 5, lock_wait: 40, hold: 1),
                       order('buy', 201, started_ms: 2, lock_start: 5, lock_wait: 0, hold: 8),
                       order('buy', 201, started_ms: 1, lock_start: 5, lock_wait: 12, hold: 8)])

      buys = run.bursts.first

      expect(buys).to(include(side: 'buy', sent: 3, filled: 2, rejected: 1, errors: 0, balance: '0.0', ledger_matches: true, shares_after: 2))
      expect(buys[:orders].map { |row| [row[:position], row[:status], row[:balance_seen]] })
        .to(eq([[1, 201, '710.2'], [2, 201, '355.1'], [3, 402, '0.0']]))
      expect(buys[:orders].map { |row| row[:started_ms] }).to(eq([2.0, 1.0, 0.0]))
    end

    it('starts the sells from what the buys left, counting the shares down') do
      run = build_run([order('sell', 201, started_ms: 0, lock_start: 5, lock_wait: 0, hold: 8),
                       order('sell', 201, started_ms: 1, lock_start: 5, lock_wait: 9, hold: 8),
                       order('sell', 402, started_ms: 2, lock_start: 5, lock_wait: 30, hold: 1)])

      expect(run.bursts.last[:orders].map { |row| [row[:balance_seen], row[:shares_seen]] })
        .to(eq([['0.0', 2], ['355.1', 1], ['710.2', 0]]))
    end

    it('flags a ledger that disagrees with the balance') do
      run = build_run([])
      run.readings['after_buys'] = { 'balance' => '355.1', 'ledger' => { 'balance' => '0.0' } }

      expect(run.bursts.first[:ledger_matches]).to(be(false))
    end
  end
end
