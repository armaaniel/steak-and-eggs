class MarketService
  class InsufficientFundsError < StandardError; end
  class InsufficientSharesError < StandardError; end
  class ApiError < StandardError; end
  class NotFoundError < StandardError; end
  class DemoError < StandardError; end

  DEMO_ERROR_SYMBOL = '!BOOM'

  MARKET_ZONE = 'America/New_York'
  MARKET_OPEN_MINUTE = (9 * 60) + 30
  MARKET_CLOSE_MINUTE = 16 * 60
  INTRADAY_TIMESPANS = ['minute', 'hour']

  DEFAULT_CHART_RANGE = '1D'

  CHART_RANGES = {
    '1D'  => {multiplier: 5,  timespan: 'minute', ttl: 5.minutes,  from: -> { Date.current - 7.days }},
    '1W'  => {multiplier: 30, timespan: 'minute', ttl: 15.minutes, from: -> { Date.current - 7.days }},
    '1M'  => {multiplier: 1,  timespan: 'hour',   ttl: 1.hour,     from: -> { Date.current - 1.month }},
    '3M'  => {multiplier: 1,  timespan: 'day',    ttl: 1.hour,     from: -> { Date.current - 3.months }},
    'YTD' => {multiplier: 1,  timespan: 'day',    ttl: 1.hour,     from: -> { Date.current.beginning_of_year }},
    '1Y'  => {multiplier: 1,  timespan: 'day',    ttl: 1.hour,     from: -> { Date.current - 1.year }},
    '5Y'  => {multiplier: 1,  timespan: 'week',   ttl: 1.hour,     from: -> { Date.current - 5.years }}
  }

  LIVE_DELAY_MS = IngesterSample::BASE_LAG_MS
  LIVE_WINDOW_MS = 60_000
  LIVE_TTL = 2.seconds
  SECOND_MS = 1000

  def self.buy(symbol:, quantity:, user_id:, idempotency_key: nil)
    ActiveSupport::Notifications.instrument("MarketService.buy.datacat") do
      earlier_buy = -> { Transaction.for_idempotency_key(user_id: user_id, key: idempotency_key, transaction_type: 'Buy', symbol: symbol, quantity: quantity) }
      transaction = earlier_buy.call
      next buy_result(transaction) if transaction

      stock_string = RedisService.safe_get("price:#{symbol}")
      stock_price = BigDecimal(stock_string || "0")
      raise(StandardError) unless stock_price.finite? && stock_price > 0

      trade_value = (quantity*stock_price).round(6)

      ActiveRecord::Base.transaction do
        user = User.lock.find(user_id)
        transaction = earlier_buy.call
        next if transaction

        position = Position.lock.find_by(user_id:user_id, symbol: symbol)

        raise(InsufficientFundsError) if user.balance < trade_value

        user.balance -= trade_value
        user.save!

          if position
            new_quantity = (position.shares + quantity)
            new_average = ((position.shares * position.average_price) + trade_value) / new_quantity

            position.update!(average_price: new_average, shares: new_quantity)
          else
            new_average = stock_price
            Position.create!(user: user, symbol: symbol, shares: quantity, average_price:new_average)
          end
          transaction = Transaction.create!(symbol: symbol, quantity: quantity, value: trade_value, transaction_type: 'Buy', user: user,
          market_price:stock_price, average_price:new_average, idempotency_key: idempotency_key)
          
          end
          CacheService.invalidate_user(user_id: user_id, positions: true)

          buy_result(transaction)
          
        end
      end

  def self.buy_result(transaction)
    {symbol: transaction.symbol, quantity: transaction.quantity, value: transaction.value,
      market_price: transaction.market_price}
  end
  private_class_method :buy_result

  def self.sell(symbol:, quantity:, user_id:, idempotency_key: nil)
    ActiveSupport::Notifications.instrument("MarketService.sell.datacat") do
      earlier_sell = -> { Transaction.for_idempotency_key(user_id: user_id, key: idempotency_key, transaction_type: 'Sell', symbol: symbol, quantity: quantity) }
      transaction = earlier_sell.call
      next sell_result(transaction) if transaction

      stock_string = RedisService.safe_get("price:#{symbol}")
      stock_price = BigDecimal(stock_string || "0")
      raise(StandardError, "Unable to fetch Stock Price for #{symbol}") unless stock_price.finite? && stock_price > 0

      trade_value = (quantity*stock_price).round(6)

      ActiveRecord::Base.transaction do
        user = User.lock.find(user_id)
        transaction = earlier_sell.call
        next if transaction

        position = Position.lock.find_by(user_id:user_id, symbol: symbol)

        raise(InsufficientSharesError) if position.nil? || position.shares < quantity

        realized_pnl = (trade_value - (position.average_price * quantity))
        avg_price = position.average_price

        user.balance += trade_value
        user.save!

        if position.shares == quantity
          position.destroy!
        else
          position.update!(shares: position.shares - quantity)
        end
        transaction = Transaction.create!(symbol:symbol, quantity:quantity, value:trade_value, transaction_type:'Sell', user: user,
        realized_pnl: realized_pnl, market_price:stock_price, average_price:avg_price, idempotency_key: idempotency_key)
        
        end
        CacheService.invalidate_user(user_id: user_id, positions: true)

        sell_result(transaction)
      end
    end

  def self.sell_result(transaction)
    {symbol: transaction.symbol, quantity: transaction.quantity, value: transaction.value, realized_pnl: transaction.realized_pnl,
      market_price: transaction.market_price}
  end
  private_class_method :sell_result

  def self.marketprice(symbol:)
    ActiveSupport::Notifications.instrument("MarketService.marketprice.datacat") do
      cached_price, cached_open = RedisService.safe_mget("price:#{symbol}", "open:#{symbol}")

      if cached_price
        return {price: cached_price, open: cached_open}
      end

      raise NotFoundError unless Ticker.exists?(symbol: symbol, delisted_at: nil)
      raise ApiError
    end
  end

  def self.marketdata(symbol:)
    ActiveSupport::Notifications.instrument('MarketService.marketdata.datacat', symbol: symbol) do
      raise DemoError, "intentional error from loading market data for #{DEMO_ERROR_SYMBOL}" if symbol == DEMO_ERROR_SYMBOL

      cached = RedisService.safe_get("market:#{symbol}")

      if cached
        return cached
      end

      raise NotFoundError unless Ticker.exists?(symbol: symbol)

      uri=URI("https://api.polygon.io/v2/snapshot/locale/us/markets/stocks/tickers/#{symbol}")
      response = polygon_get(uri)
      raise NotFoundError if response.code == '404'
      raise ApiError unless response.code == '200'

      ticker = JSON.parse(response.body)['ticker']
      bar = ticker['day']

      unless bar['o'].to_f.positive?
        bar = ticker['prevDay']
      end

      data = {open: bar['o'], high: bar['h'], low: bar['l'], volume: bar['v']}

      RedisService.safe_setex("market:#{symbol}", 5.minutes.to_i, data.to_json)
      data
    end
  end

  def self.companydata(symbol:)
    ActiveSupport::Notifications.instrument("MarketService.companydata.datacat", symbol: symbol) do
      cached = RedisService.safe_get("company:#{symbol}")

      if cached
        return cached
      end

      raise NotFoundError unless Ticker.exists?(symbol: symbol)

      uri=URI("https://api.polygon.io/v3/reference/tickers/#{symbol}")
      response = polygon_get(uri)
      raise NotFoundError if response.code == '404'
      raise ApiError unless response.code == '200'

      body = JSON.parse(response.body)
      data = {market_cap: body['results']['market_cap'], description: body['results']['description']}

      RedisService.safe_setex("company:#{symbol}", 3.days.to_i, data.to_json)
      data
    end
  end

  def self.chartdata(symbol:, range: DEFAULT_CHART_RANGE)
    config = CHART_RANGES.fetch(range)

    ActiveSupport::Notifications.instrument("MarketService.chartdata.datacat", symbol: symbol, range: range) do
      cached = RedisService.safe_get("chart:#{symbol}:#{range}")
      if cached
        return cached
      end

      raise NotFoundError unless Ticker.exists?(symbol: symbol)

      from = config[:from].call
      uri=URI("https://api.polygon.io/v2/aggs/ticker/#{symbol}/range/#{config[:multiplier]}/#{config[:timespan]}/#{from}/#{Date.current}?adjusted=true&sort=asc&limit=50000")

      response = polygon_get(uri)
      raise NotFoundError if response.code == '404'
      raise ApiError unless response.code == '200'

      body=JSON.parse(response.body)
      intraday = INTRADAY_TIMESPANS.include?(config[:timespan])

      bars = (body['results'] || []).map do |result|
        {time: Time.at(result['t']/1000).in_time_zone(MARKET_ZONE), open: result['o'], close: result['c']}
      end

      points = intraday ? session_points(bars) : bars.map { |bar| {time: bar[:time], value: bar[:close], open: bar[:open]} }
      points = latest_session(points) if range == '1D'

      first = points.first
      points = [first.merge(value: first[:open])] + points.drop(1) if first

      date_format = intraday ? "%Y-%m-%d %H:%M" : "%Y-%m-%d"
      data = points.map { |point| {date: point[:time].strftime(date_format), value: point[:value]} }

      RedisService.safe_setex("chart:#{symbol}:#{range}", config[:ttl].to_i, data.to_json)
      data
    end
  end

  def self.livedata(symbol:)
    ActiveSupport::Notifications.instrument("MarketService.livedata.datacat", symbol: symbol) do
      cached = RedisService.safe_get("live:#{symbol}")
      if cached
        return cached
      end

      raise NotFoundError unless Ticker.exists?(symbol: symbol)

      window_end =(Time.current.to_f * 1000).to_i - LIVE_DELAY_MS
      to = window_end - SECOND_MS
      from = window_end - LIVE_WINDOW_MS
      uri=URI("https://api.polygon.io/v2/aggs/ticker/#{symbol}/range/1/second/#{from}/#{to}?adjusted=true&sort=asc&limit=50000")

      response = polygon_get(uri, open_timeout: 0.5)
      raise NotFoundError if response.code == '404'
      raise ApiError unless response.code == '200'

      body=JSON.parse(response.body)
      data = (body['results'] || []).map { |result| {time: result['t'] + SECOND_MS, value: result['c']} }

      RedisService.safe_setex("live:#{symbol}", LIVE_TTL.to_i, data.to_json)
      data
    end
  end

  def self.session_points(bars)
    bars.filter_map do |bar|
      minutes = (bar[:time].hour * 60) + bar[:time].min

      if minutes >= MARKET_OPEN_MINUTE && minutes < MARKET_CLOSE_MINUTE
        {time: bar[:time], value: bar[:close], open: bar[:open]}
      elsif minutes == MARKET_CLOSE_MINUTE
        {time: bar[:time], value: bar[:open], open: bar[:open]}
      end
    end
  end
  private_class_method :session_points

  def self.latest_session(points)
    return points if points.empty?

    by_day = points.group_by { |point| point[:time].to_date }
    by_day[by_day.keys.max]
  end
  private_class_method :latest_session

  def self.polygon_get(uri, open_timeout: 1.5)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    http.open_timeout = open_timeout
    http.read_timeout = 1
    http.max_retries = 1
    http.request(Net::HTTP::Get.new(uri, 'Authorization' => "Bearer #{ENV['API_KEY']}"))
  end
  private_class_method :polygon_get
end
