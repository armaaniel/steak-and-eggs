require 'rails_helper'

RSpec.describe('concurrency runs over graphql') do
  it('lists each burst with its ledger check and orders in lock order') do
    started = Time.utc(2026, 12, 1, 3, 0, 0)
    ConcurrencyRun.create!(run_id: SecureRandom.uuid, symbol: 'AAPL', shares: 1, price: '355.10', price_after: '355.10', deposit: '355.10',
                           started_at: started, ended_at: started + 5,
                           readings: { 'funded' => { 'balance' => '355.1' },
                                       'after_buys' => { 'balance' => '0.0', 'shares' => 1, 'ledger' => { 'balance' => '0.0' } } },
                           orders: [{ 'side' => 'buy', 'request_id' => SecureRandom.uuid, 'status' => 201, 'sent_at' => 0, 'received_at' => 40,
                                      'started_at' => started.iso8601(6), 'lock_requested_ms' => 5.0, 'lock_wait_ms' => 0.0, 'lock_hold_ms' => 8.0 }])

    result = SteakAndEggsSchema.execute('{ concurrencyRuns { price deposit bursts { side filled ledgerMatches orders { position balanceSeen lockHoldMs } } } }').to_h
    run = result['data']['concurrencyRuns'].first

    expect(run).to(include('price' => '355.1', 'deposit' => '355.1'))
    expect(run['bursts'].first).to(eq({ 'side' => 'buy', 'filled' => 1, 'ledgerMatches' => true,
                                        'orders' => [{ 'position' => 1, 'balanceSeen' => '355.1', 'lockHoldMs' => 8.0 }] }))
  end
end
