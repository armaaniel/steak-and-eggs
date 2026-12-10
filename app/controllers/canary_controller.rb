class CanaryController < ApplicationController
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  SYMBOL_PREFIX = 'CANARY-'
  ROUND_TRIP_LIMIT = 60_000

  def price
    return head(:forbidden) unless synthetic?
    return head(:bad_request) unless run_id

    published_at = Time.current
    LivePriceCheck.published(run_id, at: published_at)
    ActionCable.server.broadcast("price_channel:#{SYMBOL_PREFIX}#{run_id}", { run_id: run_id, t: (published_at.to_f * 1000).round })

    head(:accepted)
  end

  def received
    return head(:forbidden) unless synthetic?

    round_trip_ms = params[:round_trip_ms]
    return head(:bad_request) unless run_id && round_trip_ms.is_a?(Numeric) && round_trip_ms.between?(0, ROUND_TRIP_LIMIT)

    LivePriceCheck.received(run_id, round_trip_ms.round) ? head(:no_content) : head(:not_found)
  end

  private

  def run_id
    given = params[:run_id].to_s
    given if given.match?(UUID)
  end
end
