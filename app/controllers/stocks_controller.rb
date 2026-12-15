class StocksController < ApplicationController
  before_action(:check_symbol, only: [:buy, :sell, :get_user_data])
  before_action(:verify_token, except: [:get_ticker_data,
    :get_chart_data,
    :get_live_data,
    :get_company_data,
    :get_market_data,
    :get_stock_price
  ])
  before_action(:read_idempotency_key, only: [:buy, :sell])

  def buy
    quantity = Integer(params[:quantity].to_s, 10, exception: false)
    return render(json: {error: "Invalid quantity"}, status: 422) unless quantity&.positive?
    raise MarketService::NotFoundError if @ticker.nil? || @ticker.delisted_at

    data = MarketService.buy(symbol:params[:symbol], user_id:@current_user.id, quantity:quantity, idempotency_key:@idempotency_key)

    render(json: data, status: 201)

  rescue MarketService::InsufficientFundsError => e
    record_error(e)
    render(json: {error: "Insufficient funds for this transaction"}, status: 422)
  rescue Transaction::IdempotencyKeyReusedError => e
    record_error(e)
    render(json: {error: "This idempotency key was already used for a different order"}, status: 422)
  rescue MarketService::NotFoundError => e
    record_error(e)
    render(json: {error: "This stock is no longer listed"}, status: 404)
  rescue => e
    report_error(e)
    render(json:{error: "Service temporarily unavailable"}, status:503)
  end

  def sell
    quantity = Integer(params[:quantity].to_s, 10, exception: false)
    return render(json: {error: "Invalid quantity"}, status: 422) unless quantity&.positive?

    data = MarketService.sell(symbol:params[:symbol], user_id:@current_user.id, quantity:quantity, idempotency_key:@idempotency_key)

    render(json: data, status: 201)

  rescue MarketService::InsufficientSharesError => e
    record_error(e)
    render(json: {error: "Insufficient shares for this transaction"}, status: 422)
  rescue Transaction::IdempotencyKeyReusedError => e
    record_error(e)
    render(json: {error: "This idempotency key was already used for a different order"}, status: 422)
  rescue => e
    report_error(e)
    render(json:{error:"Service temporarily unavailable"}, status:503)
  end

  def get_ticker_data
    data = Ticker.query(symbol: params[:symbol])
    @known_symbol = data.present?

    if data
      render(json: data)
    else
      head(:not_found)
    end

  rescue => e
    report_error(e)
    head(:not_found)
  end

  def get_chart_data
    requested = params[:range].to_s.upcase
    range = MarketService::CHART_RANGES.key?(requested) ? requested : MarketService::DEFAULT_CHART_RANGE

    data = MarketService.chartdata(symbol:params[:symbol], range: range)
    @known_symbol = true
    render(json:data)

  rescue MarketService::NotFoundError => e
    record_error(e)
    render(json:[{date:Date.current, value:0}, {date:Date.current, value:0}], status:404)
  rescue => e
    @known_symbol = true
    report_error(e)
    render(json:[{date:Date.current, value:0}, {date:Date.current, value:0}], status:503)
  end

  def get_live_data
    data = MarketService.livedata(symbol:params[:symbol])
    @known_symbol = true
    render(json:data)

  rescue MarketService::NotFoundError => e
    record_error(e)
    render(json:[], status:404)
  rescue => e
    @known_symbol = true
    report_error(e)
    render(json:[], status:503)
  end

  def get_company_data
    data = MarketService.companydata(symbol:params[:symbol])
    @known_symbol = true
    render(json: data)

  rescue MarketService::NotFoundError => e
    record_error(e)
    render(json:{market_cap:'N/A', description:'N/A'}, status:404)
  rescue => e
    @known_symbol = true
    report_error(e)
    render(json:{market_cap:'N/A', description:'N/A'}, status:503)
  end

  def get_market_data
    data = MarketService.marketdata(symbol:params[:symbol])
    @known_symbol = true
    render(json: data)

  rescue MarketService::NotFoundError => e
    record_error(e)
    render(json:{open:'N/A', high: 'N/A', low: 'N/A', volume: 'N/A', last: 'N/A'}, status:404)
  rescue => e
    @known_symbol = true
    report_error(e)
    render(json:{open:'N/A', high: 'N/A', low: 'N/A', volume: 'N/A', last: 'N/A'}, status:503)
  end

  def get_user_data
    data = PositionService.find_position(symbol: params[:symbol], user_id: @current_user.id)

    if data
      render(json: {position: data, balance: @current_user.balance})
    else
      render(json: {balance: @current_user.balance})
    end

  rescue => e
    report_error(e)
    render(json: {balance: 'N/A'}, status:503)
  end

  def get_stock_price
    data = MarketService.marketprice(symbol:params[:symbol])
    @known_symbol = true
    render(json:data)

  rescue MarketService::NotFoundError => e
    record_error(e)
    render(json:{price:"N/A", open:"N/A"}, status:404)
  rescue => e
    report_error(e)
    render(json:{price:"N/A", open:"N/A"}, status:503)
  end

  private

  def check_symbol
    @ticker = Ticker.find_by(symbol: params[:symbol])
    @known_symbol = @ticker.present?
  rescue => e
    Sentry.capture_exception(e)
    @known_symbol = false
  end

  def append_info_to_payload(payload)
    super
    return if @known_symbol

    payload[:path] = request.route_uri_pattern.delete_suffix('(.:format)')
  end
end
