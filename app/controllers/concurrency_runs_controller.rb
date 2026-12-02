class ConcurrencyRunsController < ApplicationController
  MAX_ORDERS = 500
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  before_action(:validate_request)

  rescue_from(ActiveRecord::StatementInvalid) do |e|
    Sentry.capture_exception(e)
    head(:unprocessable_entity)
  end

  # each order's timing comes from its own trace, found by request id, so the run keeps it after traces are pruned.
  # traces are written in batches, so a run imported the moment it ends can be missing a few, and the import retries
  def create
    sent = ConcurrencyRun::SIDES.flat_map { |side| @payload["#{side}s"].map { |order| order.merge('side' => side) } }
    traces = Trace.where(run_id: @payload['run_id'], request_id: sent.map { |order| order['request_id'] }).index_by(&:request_id)
    missing = sent.count { |order| traces[order['request_id']].nil? }
    return render(json: { missing: missing }, status: :unprocessable_entity) if missing.positive?

    orders = sent.map do |order|
      order.slice('side', 'request_id', 'status', 'sent_at', 'received_at').merge(ConcurrencyRun.timing(traces[order['request_id']]))
    end

    run = ConcurrencyRun.find_or_initialize_by(run_id: @payload['run_id'])
    run.update!(symbol: @payload['symbol'], shares: @payload['shares'], price: @payload['price'], price_after: @payload['price_after'],
                deposit: @payload['deposit'], username: @payload['username'],
                started_at: Time.iso8601(@payload['started_at']), ended_at: Time.iso8601(@payload['ended_at']),
                readings: @payload.slice('funded', 'after_buys', 'after_sells'), orders: orders)

    head(:created)
  end

  private

  def validate_request
    return head(:forbidden) unless synthetic?

    @payload = JSON.parse(request.raw_post)
    return head(:bad_request) unless valid_payload?

    head(:content_too_large) if too_large?
  rescue JSON::ParserError, ArgumentError, TypeError
    head(:bad_request)
  end

  def valid_payload?
    @payload.is_a?(Hash) &&
      @payload['run_id'].to_s.match?(UUID) &&
      @payload['symbol'].present? &&
      Time.iso8601(@payload['started_at'].to_s) && Time.iso8601(@payload['ended_at'].to_s) &&
      %w[price price_after deposit].all? { |key| BigDecimal(@payload[key].to_s) } &&
      %w[buys sells].all? { |key| @payload[key].is_a?(Array) && @payload[key].all? { |order| order.is_a?(Hash) && order['request_id'].to_s.match?(UUID) } }
  end

  def too_large?
    %w[buys sells].sum { |key| @payload[key].size } > MAX_ORDERS
  end
end
