require 'rails_helper'

RSpec.describe(MarketService) do
  let(:user) { create(:user) }

  def list_tsla
    Ticker.create!(symbol: "TSLA", name: "Tesla, Inc.", ticker_type: "CS", exchange: "XNAS", currency: "usd")
  end

  before do
    allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("100"))
    allow(CacheService).to(receive(:invalidate_user))
  end

  describe("buy") do
    it("creates a position and deducts balance") do
      result = MarketService.buy(symbol: "TSLA", quantity: 10, user_id: user.id)

      expect(user.reload.balance).to(eq(9000))

      position = Position.find_by(user_id: user.id, symbol: "TSLA")
      expect(position.shares).to(eq(10))
      expect(position.average_price).to(eq(100))

      transaction = Transaction.find_by(symbol: "TSLA", user_id: user.id)
      expect(transaction.quantity).to(eq(10))
      expect(transaction.value).to(eq(1000))
      expect(transaction.market_price).to(eq(100))
      expect(transaction.transaction_type).to(eq("Buy"))

      expect(result[:symbol]).to(eq("TSLA"))
      expect(result[:quantity]).to(eq(10))
      expect(result[:value]).to(eq(1000))
      expect(result[:market_price]).to(eq(100))
    end

    it("averages into an existing position") do
      Position.create!(user_id: user.id, symbol: "TSLA", shares: 10, average_price: 80)

      result = MarketService.buy(symbol: "TSLA", quantity: 10, user_id: user.id)

      position = Position.find_by(user_id: user.id, symbol: "TSLA")
      expect(position.shares).to(eq(20))
      expect(position.average_price).to(eq(90))

      expect(user.reload.balance).to(eq(9000))
      expect(result[:quantity]).to(eq(10))
      expect(result[:value]).to(eq(1000))
    end

    it("raises InsufficientFundsError when balance is too low") do
      user.update!(balance: 500)

      expect {
        MarketService.buy(symbol: "TSLA", quantity: 10, user_id: user.id)
      }.to(raise_error(MarketService::InsufficientFundsError))

      expect(user.reload.balance).to(eq(500))
      expect(Position.find_by(user_id: user.id, symbol: "TSLA")).to(be_nil)
      expect(Transaction.find_by(user_id: user.id, symbol: "TSLA")).to(be_nil)
    end

    it("raises when stock price is zero") do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("0"))

      expect {
        MarketService.buy(symbol: "TSLA", quantity: 10, user_id: user.id)
      }.to(raise_error(StandardError))
    end

    it("raises when stock price is nil") do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return(nil))

      expect {
        MarketService.buy(symbol: "TSLA", quantity: 10, user_id: user.id)
      }.to(raise_error(StandardError))
    end

    it("raises before locking anything when the stock price is NaN or Infinity") do
      expect(User).not_to(receive(:lock))

      ["NaN", "Infinity"].each do |price|
        allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return(price))

        expect {
          MarketService.buy(symbol: "TSLA", quantity: 10, user_id: user.id)
        }.to(raise_error(StandardError))
      end

      expect(user.reload.balance).to(eq(10000))
    end

    it("invalidates cache") do
      expect(CacheService).to(receive(:invalidate_user).with(user_id: user.id, positions: true))

      MarketService.buy(symbol: "TSLA", quantity: 10, user_id: user.id)
    end
    
    it("allows you to spend all of your money") do
      user.update!(balance: 1000)

      MarketService.buy(symbol: "TSLA", quantity: 10, user_id: user.id)

      position = Position.find_by(user_id: user.id, symbol: "TSLA")
      expect(user.reload.balance).to(eq(0))
      expect(position.shares).to(eq(10))
    end

    it("charges exactly quantity times a 6-decimal price") do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("0.36431"))

      MarketService.buy(symbol: "TSLA", quantity: 5, user_id: user.id)

      transaction = Transaction.find_by(symbol: "TSLA", user_id: user.id)
      expect(transaction.value).to(eq(BigDecimal("1.82155")))
      expect(transaction.market_price).to(eq(BigDecimal("0.36431")))
      expect(user.reload.balance).to(eq(BigDecimal("9998.17845")))
      expect(Position.find_by(user_id: user.id, symbol: "TSLA").average_price).to(eq(BigDecimal("0.36431")))
    end

    it("rounds a 7-decimal trade value once so the balance matches the transaction") do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("1.0000005"))

      MarketService.buy(symbol: "TSLA", quantity: 1, user_id: user.id)

      transaction = Transaction.find_by(symbol: "TSLA", user_id: user.id)
      expect(transaction.value).to(eq(BigDecimal("1.000001")))
      expect(user.reload.balance).to(eq(10000 - transaction.value))
    end

    it("buys a stock priced over $1M") do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("1500000.25"))
      user.update!(balance: 2_000_000)

      MarketService.buy(symbol: "TSLA", quantity: 1, user_id: user.id)

      expect(Transaction.find_by(symbol: "TSLA", user_id: user.id).market_price).to(eq(BigDecimal("1500000.25")))
      expect(user.reload.balance).to(eq(BigDecimal("499999.75")))
    end

    it("returns the buy a simultaneous retry committed after the first key check, instead of buying again") do
      key = SecureRandom.uuid
      other = nil
      other_started = false
      allow(RedisService).to(receive(:safe_get).with("price:TSLA")) do
        unless other_started
          other_started = true
          other = MarketService.buy(symbol: "TSLA", quantity: 1, user_id: user.id, idempotency_key: key)
        end
        "100"
      end

      result = MarketService.buy(symbol: "TSLA", quantity: 1, user_id: user.id, idempotency_key: key)

      expect(result).to(eq(other))
      expect(Transaction.where(user_id: user.id, idempotency_key: key).count).to(eq(1))
      expect(user.reload.balance).to(eq(9900))
    end
  end

  describe("sell") do
    let!(:position) { Position.create!(user_id: user.id, symbol: "TSLA", shares: 20, average_price: 80) }

    it("sells partial shares and credits balance") do
      result = MarketService.sell(symbol: "TSLA", quantity: 10, user_id: user.id)

      expect(user.reload.balance).to(eq(11000))

      position.reload
      expect(position.shares).to(eq(10))
      expect(position.average_price).to(eq(80))

      transaction = Transaction.find_by(symbol: "TSLA", user_id: user.id)
      expect(transaction.quantity).to(eq(10))
      expect(transaction.value).to(eq(1000))
      expect(transaction.market_price).to(eq(100))
      expect(transaction.transaction_type).to(eq("Sell"))
      expect(transaction.realized_pnl).to(eq(200))

      expect(result[:symbol]).to(eq("TSLA"))
      expect(result[:quantity]).to(eq(10))
      expect(result[:value]).to(eq(1000))
      expect(result[:realized_pnl]).to(eq(200))
      expect(result[:market_price]).to(eq(100))
    end

    it("destroys position when selling all shares") do
      MarketService.sell(symbol: "TSLA", quantity: 20, user_id: user.id)

      expect(user.reload.balance).to(eq(12000))
      expect(Position.find_by(user_id: user.id, symbol: "TSLA")).to(be_nil)
    end

    it("calculates negative realized pnl when selling at a loss") do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("60"))

      result = MarketService.sell(symbol: "TSLA", quantity: 10, user_id: user.id)

      expect(result[:realized_pnl]).to(eq(-200))
    end

    it("raises InsufficientSharesError when selling more than owned") do
      expect {
        MarketService.sell(symbol: "TSLA", quantity: 25, user_id: user.id)
      }.to(raise_error(MarketService::InsufficientSharesError))

      expect(user.reload.balance).to(eq(10000))
      expect(position.reload.shares).to(eq(20))
      expect(Transaction.find_by(user_id: user.id, symbol: "TSLA")).to(be_nil)
    end

    it("raises InsufficientSharesError when no position exists") do
      allow(RedisService).to(receive(:safe_get).with("price:AAPL").and_return("100"))

      expect {
        MarketService.sell(symbol: "AAPL", quantity: 5, user_id: user.id)
      }.to(raise_error(MarketService::InsufficientSharesError))
    end

    it("raises when stock price is zero") do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("0"))

      expect {
        MarketService.sell(symbol: "TSLA", quantity: 10, user_id: user.id)
      }.to(raise_error(StandardError))
    end

    it("raises when stock price is nil") do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return(nil))

      expect {
        MarketService.sell(symbol: "TSLA", quantity: 10, user_id: user.id)
      }.to(raise_error(StandardError))
    end

    it("raises before locking anything when the stock price is NaN or Infinity") do
      expect(User).not_to(receive(:lock))

      ["NaN", "Infinity"].each do |price|
        allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return(price))

        expect {
          MarketService.sell(symbol: "TSLA", quantity: 10, user_id: user.id)
        }.to(raise_error(StandardError, "Unable to fetch Stock Price for TSLA"))
      end

      expect(user.reload.balance).to(eq(10000))
      expect(position.reload.shares).to(eq(20))
    end

    it("invalidates cache") do
      expect(CacheService).to(receive(:invalidate_user).with(user_id: user.id, positions: true))

      MarketService.sell(symbol: "TSLA", quantity: 10, user_id: user.id)
    end

    it("sells more shares than a 32-bit integer holds at a 6-decimal price") do
      allow(RedisService).to(receive(:safe_get).with("price:PENNY").and_return("0.000002"))
      Position.create!(user_id: user.id, symbol: "PENNY", shares: 3_000_000_000, average_price: BigDecimal("0.000001"))

      result = MarketService.sell(symbol: "PENNY", quantity: 3_000_000_000, user_id: user.id)

      transaction = Transaction.find_by(symbol: "PENNY", user_id: user.id)
      expect(transaction.quantity).to(eq(3_000_000_000))
      expect(transaction.value).to(eq(6000))
      expect(result[:realized_pnl]).to(eq(3000))
      expect(user.reload.balance).to(eq(16000))
    end

    it("returns the sale a simultaneous retry committed after the first key check, instead of selling again") do
      key = SecureRandom.uuid
      other = nil
      other_started = false
      allow(RedisService).to(receive(:safe_get).with("price:TSLA")) do
        unless other_started
          other_started = true
          other = MarketService.sell(symbol: "TSLA", quantity: 5, user_id: user.id, idempotency_key: key)
        end
        "100"
      end

      result = MarketService.sell(symbol: "TSLA", quantity: 5, user_id: user.id, idempotency_key: key)

      expect(result).to(eq(other))
      expect(Transaction.where(user_id: user.id, idempotency_key: key).count).to(eq(1))
      expect(position.reload.shares).to(eq(15))
      expect(user.reload.balance).to(eq(10500))
    end
  end

  describe("marketprice") do
    it("returns price and open from cache") do
      allow(RedisService).to(receive(:safe_mget).with("price:TSLA", "open:TSLA").and_return(["100", "95"]))

      result = MarketService.marketprice(symbol: "TSLA")

      expect(result[:price]).to(eq("100"))
      expect(result[:open]).to(eq("95"))
    end

    it("raises ApiError when a listed ticker has no price, since the ingester should have one") do
      Ticker.create!(symbol: "TSLA", name: "Tesla, Inc.", ticker_type: "CS", exchange: "XNAS", currency: "usd")
      allow(RedisService).to(receive(:safe_mget).with("price:TSLA", "open:TSLA").and_return([nil, nil]))

      expect {
        MarketService.marketprice(symbol: "TSLA")
      }.to(raise_error(MarketService::ApiError))
    end

    it("raises NotFoundError when a delisted ticker has no price") do
      Ticker.create!(symbol: "TSE", name: "Trinseo PLC", ticker_type: "CS", exchange: "XNYS", currency: "usd", delisted_at: 1.day.ago)
      allow(RedisService).to(receive(:safe_mget).with("price:TSE", "open:TSE").and_return([nil, nil]))

      expect {
        MarketService.marketprice(symbol: "TSE")
      }.to(raise_error(MarketService::NotFoundError))
    end

    it("raises NotFoundError for a symbol that was never listed") do
      allow(RedisService).to(receive(:safe_mget).with("price:NOPE", "open:NOPE").and_return([nil, nil]))

      expect {
        MarketService.marketprice(symbol: "NOPE")
      }.to(raise_error(MarketService::NotFoundError))
    end
  end

  describe("marketdata") do
    before { list_tsla }

    let(:api_response_body) do
      { "ticker" => { "day" => { "o" => 95, "h" => 110, "l" => 90, "c" => 100, "v" => 50000 }, "prevDay" => { "o" => 98, "h" => 104, "l" => 97, "c" => 100, "v" => 900000 } } }.to_json
    end

    it("waits a second for polygon to answer and retries once on a new connection, so a stuck call gives up in about two seconds") do
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))

      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      expect(http).to(receive(:open_timeout=).with(1.5))
      expect(http).to(receive(:read_timeout=).with(1))
      expect(http).to(receive(:max_retries=).with(1))
      allow(http).to(receive(:request).and_return(instance_double(Net::HTTPResponse, code: "200", body: api_response_body)))
      allow(Net::HTTP).to(receive(:new).and_return(http))

      MarketService.marketdata(symbol: "TSLA")
    end

    it("sends the api key to polygon in a header, never in the url, so nothing that records urls can see it") do
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      allow(ENV).to(receive(:[]).and_call_original)
      allow(ENV).to(receive(:[]).with("API_KEY").and_return("test-key"))

      sent = nil
      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      allow(http).to(receive(:open_timeout=))
      allow(http).to(receive(:read_timeout=))
      allow(http).to(receive(:max_retries=))
      allow(http).to(receive(:request)) do |request|
        sent = request
        instance_double(Net::HTTPResponse, code: "200", body: api_response_body)
      end
      allow(Net::HTTP).to(receive(:new).and_return(http))

      MarketService.marketdata(symbol: "TSLA")

      expect(sent["Authorization"]).to(eq("Bearer test-key"))
      expect(sent.path).not_to(include("test-key"))
    end

    it("raises the demo error inside the marketdata span, before the cache, the ticker check or polygon") do
      expect(RedisService).not_to(receive(:safe_get))
      expect(Ticker).not_to(receive(:exists?))
      expect(Net::HTTP).not_to(receive(:new))

      payloads = []
      record = ->(*, payload) { payloads << payload }

      ActiveSupport::Notifications.subscribed(record, "MarketService.marketdata.datacat") do
        expect { MarketService.marketdata(symbol: "!BOOM") }.to(raise_error(MarketService::DemoError))
      end

      expect(payloads.last[:exception]&.first).to(eq("MarketService::DemoError"))
    end

    it("treats a symbol that only looks like the demo one as a normal lookup") do
      allow(RedisService).to(receive(:safe_get).with("market:BOOM").and_return(nil))
      allow(RedisService).to(receive(:safe_get).with("market:!boom").and_return(nil))

      expect { MarketService.marketdata(symbol: "BOOM") }.to(raise_error(MarketService::NotFoundError))
      expect { MarketService.marketdata(symbol: "!boom") }.to(raise_error(MarketService::NotFoundError))
    end

    it("returns cached data on cache hit") do
      cached = { open: 95, high: 110, low: 90, volume: 50000 }.to_json
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(cached))

      result = MarketService.marketdata(symbol: "TSLA")

      expect(result).to(eq(cached))
    end

    it("fetches from API on cache miss and caches result") do
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))

      response = instance_double(Net::HTTPResponse, code: "200", body: api_response_body)
      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      allow(http).to(receive(:open_timeout=))
      allow(http).to(receive(:read_timeout=))
      allow(http).to(receive(:max_retries=))
      allow(http).to(receive(:request).and_return(response))
      allow(Net::HTTP).to(receive(:new).and_return(http))

      result = MarketService.marketdata(symbol: "TSLA")

      expect(result).to(eq({ open: 95, high: 110, low: 90, volume: 50000 }))
      expect(RedisService).to(have_received(:safe_setex).with("market:TSLA", 300, anything))
    end

    it("uses the previous day in the same call when today has no open yet") do
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))

      snapshot = { "ticker" => { "day" => { "o" => 0, "h" => 0, "l" => 0, "c" => 0, "v" => 0 }, "prevDay" => { "o" => 98, "h" => 104, "l" => 97, "c" => 100, "v" => 900000 } } }.to_json
      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      allow(http).to(receive(:open_timeout=))
      allow(http).to(receive(:read_timeout=))
      allow(http).to(receive(:max_retries=))
      allow(http).to(receive(:request).and_return(instance_double(Net::HTTPResponse, code: "200", body: snapshot)))
      allow(Net::HTTP).to(receive(:new).and_return(http))

      result = MarketService.marketdata(symbol: "TSLA")

      expect(result).to(eq({ open: 98, high: 104, low: 97, volume: 900000 }))
      expect(http).to(have_received(:request).once)
      expect(RedisService).to(have_received(:safe_setex).with("market:TSLA", 300, result.to_json))
    end

    it("raises ApiError on non-200 response") do
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(nil))

      response = instance_double(Net::HTTPResponse, code: "500")
      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      allow(http).to(receive(:open_timeout=))
      allow(http).to(receive(:read_timeout=))
      allow(http).to(receive(:max_retries=))
      allow(http).to(receive(:request).and_return(response))
      allow(Net::HTTP).to(receive(:new).and_return(http))

      expect {
        MarketService.marketdata(symbol: "TSLA")
      }.to(raise_error(MarketService::ApiError))
    end
  end

  describe("companydata") do
    before { list_tsla }

    let(:api_response_body) do
      { "results" => { "market_cap" => 800000000000, "description" => "Electric vehicles" } }.to_json
    end

    it("returns cached data on cache hit") do
      cached = { market_cap: 800000000000, description: "Electric vehicles" }.to_json
      allow(RedisService).to(receive(:safe_get).with("company:TSLA").and_return(cached))

      result = MarketService.companydata(symbol: "TSLA")

      expect(result).to(eq(cached))
    end

    it("fetches from API on cache miss and caches result") do
      allow(RedisService).to(receive(:safe_get).with("company:TSLA").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))

      response = instance_double(Net::HTTPResponse, code: "200", body: api_response_body)
      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      allow(http).to(receive(:open_timeout=))
      allow(http).to(receive(:read_timeout=))
      allow(http).to(receive(:max_retries=))
      allow(http).to(receive(:request).and_return(response))
      allow(Net::HTTP).to(receive(:new).and_return(http))

      result = MarketService.companydata(symbol: "TSLA")

      expect(result).to(eq({ market_cap: 800000000000, description: "Electric vehicles" }))
      expect(RedisService).to(have_received(:safe_setex).with("company:TSLA", 3.days.to_i, anything))
    end

    it("raises ApiError on non-200 response") do
      allow(RedisService).to(receive(:safe_get).with("company:TSLA").and_return(nil))

      response = instance_double(Net::HTTPResponse, code: "500")
      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      allow(http).to(receive(:open_timeout=))
      allow(http).to(receive(:read_timeout=))
      allow(http).to(receive(:max_retries=))
      allow(http).to(receive(:request).and_return(response))
      allow(Net::HTTP).to(receive(:new).and_return(http))

      expect {
        MarketService.companydata(symbol: "TSLA")
      }.to(raise_error(MarketService::ApiError))
    end
  end

  describe("chartdata") do
    before { list_tsla }

    let(:api_response_body) do
      { "results" => [
        { "t" => 1700000000000, "o" => 195, "c" => 200 },
        { "t" => 1700086400000, "o" => 201, "c" => 205 }
      ] }.to_json
    end

    let(:intraday_response_body) do
      { "results" => [
        { "t" => 1704205800000, "o" => 100, "c" => 101 },
        { "t" => 1704283200000, "o" => 150, "c" => 151 },
        { "t" => 1704292200000, "o" => 200, "c" => 201 },
        { "t" => 1704294000000, "o" => 202, "c" => 203 },
        { "t" => 1704315600000, "o" => 210, "c" => 215 }
      ] }.to_json
    end

    def stub_polygon(body)
      response = instance_double(Net::HTTPResponse, code: "200", body: body)
      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      allow(http).to(receive(:open_timeout=))
      allow(http).to(receive(:read_timeout=))
      allow(http).to(receive(:max_retries=))
      allow(http).to(receive(:request).and_return(response))
      allow(Net::HTTP).to(receive(:new).and_return(http))
    end

    it("returns cached data on cache hit") do
      cached = [{ date: "2023-11-14 09:30", value: 200 }].to_json
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1D").and_return(cached))

      result = MarketService.chartdata(symbol: "TSLA")

      expect(result).to(eq(cached))
    end

    it("fetches from API on cache miss and caches result") do
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:3M").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      stub_polygon(api_response_body)

      result = MarketService.chartdata(symbol: "TSLA", range: "3M")

      expect(result.length).to(eq(2))
      expect(result[1][:value]).to(eq(205))
      expect(RedisService).to(have_received(:safe_setex).with("chart:TSLA:3M", 1.hour.to_i, anything))
    end

    it("starts the series at the first bar's open rather than its close") do
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:3M").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      stub_polygon(api_response_body)

      result = MarketService.chartdata(symbol: "TSLA", range: "3M")

      expect(result[0][:value]).to(eq(195))
    end

    it("keeps only the latest regular session for the 1D range") do
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1D").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      stub_polygon(intraday_response_body)

      result = MarketService.chartdata(symbol: "TSLA", range: "1D")

      expect(result).to(eq([
        { date: "2024-01-03 09:30", value: 200 },
        { date: "2024-01-03 10:00", value: 203 },
        { date: "2024-01-03 16:00", value: 210 }
      ]))
      expect(RedisService).to(have_received(:safe_setex).with("chart:TSLA:1D", 5.minutes.to_i, anything))
    end

    it("takes the closing auction from the 16:00 bar's open, not its close") do
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1D").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      stub_polygon(intraday_response_body)

      result = MarketService.chartdata(symbol: "TSLA", range: "1D")

      expect(result.last).to(eq({ date: "2024-01-03 16:00", value: 210 }))
    end

    it("drops premarket bars from intraday ranges") do
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1W").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      stub_polygon(intraday_response_body)

      result = MarketService.chartdata(symbol: "TSLA", range: "1W")

      expect(result.map { |point| point[:date] }).to_not(include("2024-01-03 07:00"))
    end

    it("returns an empty series when the API reports no bars") do
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1D").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      stub_polygon({ "resultsCount" => 0 }.to_json)

      expect(MarketService.chartdata(symbol: "TSLA", range: "1D")).to(eq([]))
    end

    it("raises KeyError on an unknown range") do
      expect {
        MarketService.chartdata(symbol: "TSLA", range: "2H")
      }.to(raise_error(KeyError))
    end

    it("raises ApiError on non-200 response") do
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1D").and_return(nil))

      response = instance_double(Net::HTTPResponse, code: "500")
      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      allow(http).to(receive(:open_timeout=))
      allow(http).to(receive(:read_timeout=))
      allow(http).to(receive(:max_retries=))
      allow(http).to(receive(:request).and_return(response))
      allow(Net::HTTP).to(receive(:new).and_return(http))

      expect {
        MarketService.chartdata(symbol: "TSLA")
      }.to(raise_error(MarketService::ApiError))
    end
  end

  describe("livedata") do
    include ActiveSupport::Testing::TimeHelpers

    before do
      travel_to(Time.utc(2026, 10, 7, 19, 30, 0))
      list_tsla
    end

    let(:now_ms) { Time.utc(2026, 10, 7, 19, 30, 0).to_i * 1000 }
    let(:window_end_ms) { now_ms - 902_000 }

    let(:api_response_body) do
      { "results" => [
        { "t" => window_end_ms - 2000, "o" => 336.70, "c" => 336.75 },
        { "t" => window_end_ms - 1000, "o" => 336.75, "c" => 336.69 }
      ] }.to_json
    end

    it("gives polygon half a second to connect, so the live chart fails fast and catches up on its next poll") do
      allow(RedisService).to(receive(:safe_get).with("live:TSLA").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))

      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      expect(http).to(receive(:open_timeout=).with(0.5))
      expect(http).to(receive(:read_timeout=).with(1))
      expect(http).to(receive(:max_retries=).with(1))
      allow(http).to(receive(:request).and_return(instance_double(Net::HTTPResponse, code: "200", body: api_response_body)))
      allow(Net::HTTP).to(receive(:new).and_return(http))

      MarketService.livedata(symbol: "TSLA")
    end

    def stub_polygon(body, code: "200")
      response = instance_double(Net::HTTPResponse, code: code, body: body)
      http = instance_double(Net::HTTP)
      allow(http).to(receive(:use_ssl=))
      allow(http).to(receive(:open_timeout=))
      allow(http).to(receive(:read_timeout=))
      allow(http).to(receive(:max_retries=))
      allow(http).to(receive(:request).and_return(response))
      allow(Net::HTTP).to(receive(:new).and_return(http))
    end

    it("returns cached data on cache hit") do
      cached = [{ time: window_end_ms, value: 336.69 }].to_json
      allow(RedisService).to(receive(:safe_get).with("live:TSLA").and_return(cached))

      expect(MarketService.livedata(symbol: "TSLA")).to(eq(cached))
    end

    it("asks for one-second bars over the minute that ended 902 seconds ago") do
      allow(RedisService).to(receive(:safe_get).with("live:TSLA").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      allow(Net::HTTP::Get).to(receive(:new).and_call_original)
      stub_polygon(api_response_body)

      MarketService.livedata(symbol: "TSLA")

      expected_path = "/v2/aggs/ticker/TSLA/range/1/second/#{window_end_ms - 60_000}/#{window_end_ms - 1000}"
      expect(Net::HTTP::Get).to(have_received(:new).with(satisfy { |uri| uri.path == expected_path }, anything))
    end

    it("places each bar at the end of its second and caches for two seconds") do
      allow(RedisService).to(receive(:safe_get).with("live:TSLA").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      stub_polygon(api_response_body)

      result = MarketService.livedata(symbol: "TSLA")

      expect(result).to(eq([
        { time: window_end_ms - 1000, value: 336.75 },
        { time: window_end_ms, value: 336.69 }
      ]))
      expect(RedisService).to(have_received(:safe_setex).with("live:TSLA", 2, result.to_json))
    end

    it("returns an empty series when there were no trades in the minute") do
      allow(RedisService).to(receive(:safe_get).with("live:TSLA").and_return(nil))
      allow(RedisService).to(receive(:safe_setex))
      stub_polygon({ "resultsCount" => 0 }.to_json)

      expect(MarketService.livedata(symbol: "TSLA")).to(eq([]))
    end

    it("raises ApiError on non-200 response") do
      allow(RedisService).to(receive(:safe_get).with("live:TSLA").and_return(nil))
      stub_polygon("", code: "500")

      expect {
        MarketService.livedata(symbol: "TSLA")
      }.to(raise_error(MarketService::ApiError))
    end
  end

end