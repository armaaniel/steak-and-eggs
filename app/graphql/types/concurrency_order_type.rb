module Types
  class ConcurrencyOrderType < Types::BaseObject
    field(:position, Integer, null: false, description: 'when it got the account lock, 1 being first')
    field(:request_id, ID, null: false)
    field(:trace_id, ID, description: 'its trace, kept with the run')
    field(:status, Integer, null: false, description: '201 filled, 402 rejected for insufficient funds or shares')
    field(:started_ms, Float, description: 'when it started on the server, from the first order of its burst')
    field(:lock_requested_ms, Float, description: 'from its start until it asked for the account lock')
    field(:lock_wait_ms, Float, description: 'waiting for the account lock')
    field(:lock_hold_ms, Float, description: 'holding the account lock, until its COMMIT or ROLLBACK was sent')
    field(:server_ms, Float, description: 'its whole time on the server')
    field(:balance_seen, String, description: 'the balance when it got the lock')
    field(:shares_seen, Integer, description: 'the shares held when it got the lock, which decide a sell')
  end
end
