class CanaryController < ApplicationController
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  SYMBOL_PREFIX = 'CANARY-'

  def price
    return head(:forbidden) unless synthetic?

    run_id = params[:run_id].to_s
    return head(:bad_request) unless run_id.match?(UUID)

    ActionCable.server.broadcast("price_channel:#{SYMBOL_PREFIX}#{run_id}", { run_id: run_id, t: (Time.current.to_f * 1000).round })

    head(:accepted)
  end
end
