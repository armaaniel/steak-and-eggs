class ConcurrencyRun < ApplicationRecord
  SIDES = %w[buy sell].freeze
  FILLED = 201
  REJECTED = 402

  def self.ordered
    order(:started_at)
  end

  # when an order started on the server and how it spent its time around the account's row lock, from its trace.
  # the lock is released when the COMMIT or ROLLBACK is sent, so the hold ends there
  def self.timing(trace)
    started = trace.created_at - (trace.duration / 1000.0)
    spans = trace.spans || []
    lock = spans.find { |span| span['category'] == 'sql' && span['sql'].to_s.include?('FOR UPDATE') }
    release = spans.find { |span| %w[COMMIT ROLLBACK].include?(span['name']) }
    timing = { trace_id: trace.id, started_at: started.utc.iso8601(6), server_ms: trace.duration.round(2) }
    return timing unless lock && release

    timing.merge(lock_requested_ms: lock['start'].round(2), lock_wait_ms: lock['duration'].round(2),
                 lock_hold_ms: (release['start'] - lock['start'] - lock['duration']).round(2))
  end

  def readings_after(side)
    readings[side == 'buy' ? 'after_buys' : 'after_sells'] || {}
  end

  def bursts
    SIDES.map { |side| burst(side) }
  end

  private

  def burst(side)
    rows = orders.select { |order| order['side'] == side }
    after = readings_after(side)

    { side: side,
      sent: rows.size,
      filled: rows.count { |order| order['status'] == FILLED },
      rejected: rows.count { |order| order['status'] == REJECTED },
      errors: rows.count { |order| ![FILLED, REJECTED].include?(order['status']) },
      balance: after['balance'],
      ledger_balance: after.dig('ledger', 'balance'),
      shares_after: after['shares'],
      ledger_matches: after['balance'].present? && BigDecimal(after['balance']) == BigDecimal(after.dig('ledger', 'balance').to_s),
      sent_within_ms: spread(rows, 'sent_at', 'sent_at'),
      settled_ms: spread(rows, 'sent_at', 'received_at'),
      orders: in_lock_order(side, rows) }
  end

  def spread(rows, from, to)
    return nil if rows.empty?

    rows.map { |order| order[to] }.max - rows.map { |order| order[from] }.min
  end

  # every order on the server's clock, from the moment the first one started, in the order each got the lock.
  # each one saw the balance and shares the fills before it left
  def in_lock_order(side, rows)
    first = rows.filter_map { |order| order['started_at'] && Time.iso8601(order['started_at']) }.min
    sorted = rows.sort_by { |order| locked_at(order) || Float::INFINITY }
    before = readings[side == 'buy' ? 'funded' : 'after_buys'] || {}
    balance = BigDecimal(before['balance'] || '0')
    shares = before['shares'].to_i
    step = side == 'buy' ? 1 : -1

    sorted.each_with_index.map do |order, index|
      seen = { balance_seen: balance.to_s('F'), shares_seen: shares }
      if order['status'] == FILLED
        balance -= step * price
        shares += step
      end

      order.symbolize_keys.merge(seen).merge(position: index + 1,
                                             started_ms: order['started_at'] && ((Time.iso8601(order['started_at']) - first) * 1000).round(2))
    end
  end

  def locked_at(order)
    return nil unless order['started_at'] && order['lock_wait_ms']

    Time.iso8601(order['started_at']) + ((order['lock_requested_ms'] + order['lock_wait_ms']) / 1000.0)
  end
end
