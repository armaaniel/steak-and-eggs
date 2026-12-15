require 'rails_helper'

RSpec.describe("Stocks", type: :request) do
  let(:user) { create(:user) }
  let(:headers) { auth_headers(user) }

  def list_tickers
    Ticker.create!(symbol: "TSLA", name: "Tesla, Inc.", ticker_type: "CS", exchange: "NASDAQ", currency: "USD")
    Ticker.create!(symbol: "TSE", name: "Trinseo PLC", ticker_type: "CS", exchange: "XNYS", currency: "usd", delisted_at: 1.day.ago)
  end

  def polygon_answers(code)
    http = instance_double(Net::HTTP)
    allow(http).to(receive(:use_ssl=))
    allow(http).to(receive(:open_timeout=))
    allow(http).to(receive(:read_timeout=))
    allow(http).to(receive(:max_retries=))
    allow(http).to(receive(:request).and_return(instance_double(Net::HTTPResponse, code: code)))
    allow(Net::HTTP).to(receive(:new).and_return(http))
  end

  describe "POST /stocks/:symbol/buy" do
    before do
      Ticker.create!(symbol: "TSLA", name: "Tesla, Inc.", ticker_type: "CS", exchange: "NASDAQ", currency: "USD")
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("100"))
      allow(CacheService).to(receive(:invalidate_user))
    end

    it "returns 404 without reporting for a delisted ticker" do
      Ticker.create!(symbol: "TSE", name: "Trinseo PLC", ticker_type: "CS", exchange: "XNYS", currency: "usd", delisted_at: 1.day.ago)
      allow(RedisService).to(receive(:safe_get).with("price:TSE").and_return("5"))
      allow(Sentry).to(receive(:capture_exception))

      post "/stocks/TSE/buy", params: { quantity: 1 }, headers: headers

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body)["error"]).to(eq("This stock is no longer listed"))
      expect(Sentry).not_to(have_received(:capture_exception))
      expect(user.reload.balance).to(eq(10000))
      expect(Position.find_by(user_id: user.id, symbol: "TSE")).to(be_nil)
    end

    it "returns 404 without touching the balance for a symbol that isn't a ticker" do
      post "/stocks/BRUHH/buy", params: { quantity: 1 }, headers: headers

      expect(response).to(have_http_status(404))
      expect(user.reload.balance).to(eq(10000))
      expect(Transaction.where(user_id: user.id)).to(be_empty)
    end

    it "returns 201 with trade data" do
      post "/stocks/TSLA/buy", params: { quantity: 5 }, headers: headers

      expect(response).to(have_http_status(201))

      body = JSON.parse(response.body)
      expect(body["symbol"]).to(eq("TSLA"))
      expect(body["quantity"]).to(eq(5))
      expect(body["value"].to_f).to(eq(500.0))
      expect(body["market_price"].to_f).to(eq(100.0))
    end

    it "returns 422 when quantity is zero" do
      post "/stocks/TSLA/buy", params: { quantity: 0 }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid quantity"))
    end

    it "returns 422 when quantity is negative" do
      post "/stocks/TSLA/buy", params: { quantity: -5 }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid quantity"))
    end

    it "returns 422 when quantity is blank" do
      post "/stocks/TSLA/buy", params: {}, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid quantity"))
    end

    it "returns 422 instead of guessing when quantity isn't a whole number" do
      ["1.9", "1e3", "5abc", "0x10"].each do |quantity|
        post "/stocks/TSLA/buy", params: { quantity: quantity }, headers: headers

        expect(response).to(have_http_status(422))
        expect(JSON.parse(response.body)["error"]).to(eq("Invalid quantity"))
      end

      post "/stocks/TSLA/buy", params: { quantity: 2.7 }.to_json, headers: headers.merge("CONTENT_TYPE" => "application/json")

      expect(response).to(have_http_status(422))
      expect(user.reload.balance).to(eq(10000))
      expect(Transaction.where(user_id: user.id)).to(be_empty)
    end

    it "reads a quantity with a leading zero as base 10" do
      post "/stocks/TSLA/buy", params: { quantity: "010" }, headers: headers

      expect(response).to(have_http_status(201))
      expect(JSON.parse(response.body)["quantity"]).to(eq(10))
    end

    it "buys once when the same idempotency key is sent twice, and answers the retry with the first trade" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      post "/stocks/TSLA/buy", params: { quantity: 5 }, headers: retry_headers
      first = response.body

      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("110"))
      post "/stocks/TSLA/buy", params: { quantity: 5 }, headers: retry_headers

      expect(response).to(have_http_status(201))
      expect(response.body).to(eq(first))
      expect(Transaction.where(user_id: user.id, transaction_type: "Buy").count).to(eq(1))
      expect(user.reload.balance).to(eq(9500))
      expect(Position.find_by(user_id: user.id, symbol: "TSLA").shares).to(eq(5))
    end

    it "answers a retry with the first trade even when the price is unavailable" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      post "/stocks/TSLA/buy", params: { quantity: 5 }, headers: retry_headers
      first = response.body

      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return(nil))
      post "/stocks/TSLA/buy", params: { quantity: 5 }, headers: retry_headers

      expect(response).to(have_http_status(201))
      expect(response.body).to(eq(first))
    end

    it "returns 422 without trading when an idempotency key comes back with a different order" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      post "/stocks/TSLA/buy", params: { quantity: 5 }, headers: retry_headers
      post "/stocks/TSLA/buy", params: { quantity: 6 }, headers: retry_headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("This idempotency key was already used for a different order"))
      expect(Transaction.where(user_id: user.id, transaction_type: "Buy").count).to(eq(1))
      expect(user.reload.balance).to(eq(9500))
    end

    it "returns 422 without trading when the idempotency key isn't a UUID" do
      post "/stocks/TSLA/buy", params: { quantity: 5 }, headers: headers.merge("Idempotency-Key" => "not-a-uuid")

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid idempotency key"))
      expect(Transaction.where(user_id: user.id)).to(be_empty)
    end

    it "treats requests without a key, or with different keys, as separate orders" do
      2.times { post "/stocks/TSLA/buy", params: { quantity: 1 }, headers: headers }
      2.times { post "/stocks/TSLA/buy", params: { quantity: 1 }, headers: headers.merge("Idempotency-Key" => SecureRandom.uuid) }

      expect(Transaction.where(user_id: user.id, transaction_type: "Buy").count).to(eq(4))
      expect(user.reload.balance).to(eq(9600))
    end

    it "returns 422 on insufficient funds without reporting it to sentry" do
      user.update!(balance: 1)
      expect(Sentry).not_to(receive(:capture_exception))

      post "/stocks/TSLA/buy", params: { quantity: 5 }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Insufficient funds for this transaction"))
    end

    it "returns 503 on unexpected service error" do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return(nil))

      post "/stocks/TSLA/buy", params: { quantity: 5 }, headers: headers

      expect(response).to(have_http_status(503))
      expect(JSON.parse(response.body)["error"]).to(eq("Service temporarily unavailable"))
    end

    it "returns 401 without auth token" do
      post "/stocks/TSLA/buy", params: { quantity: 5 }

      expect(response).to(have_http_status(401))
    end
  end

  describe "POST /stocks/:symbol/sell" do
    before do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("100"))
      allow(CacheService).to(receive(:invalidate_user))
      Position.create!(user_id: user.id, symbol: "TSLA", shares: 20, average_price: 80)
    end

    it "returns 201 with trade data including realized pnl" do
      post "/stocks/TSLA/sell", params: { quantity: 10 }, headers: headers

      expect(response).to(have_http_status(201))

      body = JSON.parse(response.body)
      expect(body["symbol"]).to(eq("TSLA"))
      expect(body["quantity"]).to(eq(10))
      expect(body["realized_pnl"].to_f).to(eq(200.0))
    end

    it "sells once when the same idempotency key is sent twice, and answers the retry with the first sale" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      post "/stocks/TSLA/sell", params: { quantity: 10 }, headers: retry_headers
      first = response.body

      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return("110"))
      post "/stocks/TSLA/sell", params: { quantity: 10 }, headers: retry_headers

      expect(response).to(have_http_status(201))
      expect(response.body).to(eq(first))
      expect(Transaction.where(user_id: user.id, transaction_type: "Sell").count).to(eq(1))
      expect(user.reload.balance).to(eq(11000))
      expect(Position.find_by(user_id: user.id, symbol: "TSLA").shares).to(eq(10))
    end

    it "answers a retry of a sale that sold every share with the first sale, not insufficient shares" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      post "/stocks/TSLA/sell", params: { quantity: 20 }, headers: retry_headers
      first = response.body

      post "/stocks/TSLA/sell", params: { quantity: 20 }, headers: retry_headers

      expect(response).to(have_http_status(201))
      expect(response.body).to(eq(first))
      expect(user.reload.balance).to(eq(12000))
    end

    it "answers a retry with the first sale even when the price is unavailable" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      post "/stocks/TSLA/sell", params: { quantity: 10 }, headers: retry_headers
      first = response.body

      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return(nil))
      post "/stocks/TSLA/sell", params: { quantity: 10 }, headers: retry_headers

      expect(response).to(have_http_status(201))
      expect(response.body).to(eq(first))
    end

    it "returns 422 without trading when an idempotency key comes back with a different order" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      post "/stocks/TSLA/sell", params: { quantity: 10 }, headers: retry_headers
      post "/stocks/TSLA/sell", params: { quantity: 5 }, headers: retry_headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("This idempotency key was already used for a different order"))
      expect(Transaction.where(user_id: user.id, transaction_type: "Sell").count).to(eq(1))
      expect(user.reload.balance).to(eq(11000))
    end

    it "returns 422 without trading when a buy's idempotency key comes back as a sell" do
      key = SecureRandom.uuid
      Transaction.create!(user: user, symbol: "TSLA", quantity: 10, value: 1000, transaction_type: "Buy", market_price: 100, idempotency_key: key)

      post "/stocks/TSLA/sell", params: { quantity: 10 }, headers: headers.merge("Idempotency-Key" => key)

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("This idempotency key was already used for a different order"))
      expect(Transaction.where(user_id: user.id, transaction_type: "Sell")).to(be_empty)
      expect(user.reload.balance).to(eq(10000))
    end

    it "returns 422 without trading when the idempotency key isn't a UUID" do
      post "/stocks/TSLA/sell", params: { quantity: 10 }, headers: headers.merge("Idempotency-Key" => "not-a-uuid")

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid idempotency key"))
      expect(Transaction.where(user_id: user.id)).to(be_empty)
    end

    it "returns 422 when quantity is zero" do
      post "/stocks/TSLA/sell", params: { quantity: 0 }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid quantity"))
    end

    it "returns 422 when quantity is blank" do
      post "/stocks/TSLA/sell", params: {}, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid quantity"))
    end

    it "returns 422 instead of guessing when quantity isn't a whole number" do
      ["1.9", "1e3", "5abc", "0x10"].each do |quantity|
        post "/stocks/TSLA/sell", params: { quantity: quantity }, headers: headers

        expect(response).to(have_http_status(422))
        expect(JSON.parse(response.body)["error"]).to(eq("Invalid quantity"))
      end

      expect(Position.find_by(user_id: user.id, symbol: "TSLA").shares).to(eq(20))
      expect(Transaction.where(user_id: user.id)).to(be_empty)
    end

    it "returns 422 on insufficient shares without reporting it to sentry" do
      expect(Sentry).not_to(receive(:capture_exception))

      post "/stocks/TSLA/sell", params: { quantity: 100 }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Insufficient shares for this transaction"))
    end

    it "returns 503 on unexpected service error" do
      allow(RedisService).to(receive(:safe_get).with("price:TSLA").and_return(nil))

      post "/stocks/TSLA/sell", params: { quantity: 5 }, headers: headers

      expect(response).to(have_http_status(503))
      expect(JSON.parse(response.body)["error"]).to(eq("Service temporarily unavailable"))
    end

    it "returns 401 without auth token" do
      post "/stocks/TSLA/sell", params: { quantity: 5 }

      expect(response).to(have_http_status(401))
    end
  end

  describe "GET /stocks/:symbol/tickerdata" do
    it "returns ticker data when found" do
      Ticker.create!(symbol: "TSLA", name: "Tesla, Inc.", ticker_type: "CS", exchange: "NASDAQ", currency: "USD")
      allow(RedisService).to(receive(:safe_get).and_return(nil))
      allow(RedisService).to(receive(:safe_setex))

      get "/stocks/TSLA/tickerdata", headers: headers

      expect(response).to(have_http_status(200))

      body = JSON.parse(response.body)
      expect(body["name"]).to(eq("Tesla, Inc."))
    end

    it "returns 404 when ticker not found" do
      allow(RedisService).to(receive(:safe_get).and_return(nil))

      get "/stocks/FAKE/tickerdata", headers: headers

      expect(response).to(have_http_status(404))
    end

    it "returns ticker data without an auth token" do
      Ticker.create!(symbol: "TSLA", name: "Tesla, Inc.", ticker_type: "CS", exchange: "NASDAQ", currency: "USD")
      allow(RedisService).to(receive(:safe_get).and_return(nil))
      allow(RedisService).to(receive(:safe_setex))

      get "/stocks/TSLA/tickerdata"

      expect(response).to(have_http_status(200))
    end
  end

  describe "GET /stocks/:symbol/chartdata" do
    before { list_tickers }

    it "returns chart data from cache" do
      cached = [{ date: "2024-01-02 09:30", value: 200 }].to_json
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1D").and_return(cached))

      get "/stocks/TSLA/chartdata", headers: headers

      expect(response).to(have_http_status(200))
    end

    it "serves the requested range from its own cache key" do
      cached = [{ date: "2024-01-01", value: 200 }].to_json
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1Y").and_return(cached))

      get "/stocks/TSLA/chartdata", params: { range: "1y" }, headers: headers

      expect(response).to(have_http_status(200))
    end

    it "falls back to the default range when the range is unknown" do
      cached = [{ date: "2024-01-02 09:30", value: 200 }].to_json
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1D").and_return(cached))

      get "/stocks/TSLA/chartdata", params: { range: "2H" }, headers: headers

      expect(response).to(have_http_status(200))
    end

    it "returns fallback data on service error" do
      allow(RedisService).to(receive(:safe_get).with("chart:TSLA:1D").and_return(nil))
      allow(Net::HTTP).to(receive(:get_response).and_raise(StandardError))
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSLA/chartdata", headers: headers

      expect(response).to(have_http_status(503))

      body = JSON.parse(response.body)
      expect(body).to(be_an(Array))
      expect(body.length).to(eq(2))
    end

    it "returns 404 without calling polygon for a symbol that isn't a ticker" do
      allow(RedisService).to(receive(:safe_get).with("chart:BRUHH:1D").and_return(nil))
      allow(Net::HTTP).to(receive(:new))

      get "/stocks/BRUHH/chartdata", headers: headers

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body).length).to(eq(2))
      expect(Net::HTTP).not_to(have_received(:new))
    end

    it "returns 404 without reporting when polygon does not know the symbol" do
      allow(RedisService).to(receive(:safe_get).with("chart:TSE:1D").and_return(nil))
      polygon_answers("404")
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSE/chartdata", headers: headers

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body).length).to(eq(2))
      expect(Sentry).not_to(have_received(:capture_exception))
    end
  end

  describe "GET /stocks/:symbol/livedata" do
    before { list_tickers }

    it "returns live data from cache without an auth token" do
      cached = [{ time: 1759865098000, value: 336.69 }].to_json
      allow(RedisService).to(receive(:safe_get).with("live:TSLA").and_return(cached))

      get "/stocks/TSLA/livedata"

      expect(response).to(have_http_status(200))
      expect(JSON.parse(response.body)).to(eq([{ "time" => 1759865098000, "value" => 336.69 }]))
    end

    it "returns an empty series on service error" do
      allow(RedisService).to(receive(:safe_get).with("live:TSLA").and_return(nil))
      allow(Net::HTTP).to(receive(:new).and_raise(StandardError))
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSLA/livedata"

      expect(response).to(have_http_status(503))
      expect(JSON.parse(response.body)).to(eq([]))
    end

    it "returns 404 without calling polygon for a symbol that isn't a ticker" do
      allow(RedisService).to(receive(:safe_get).with("live:BRUHH").and_return(nil))
      allow(Net::HTTP).to(receive(:new))

      get "/stocks/BRUHH/livedata"

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body)).to(eq([]))
      expect(Net::HTTP).not_to(have_received(:new))
    end

    it "returns 404 without reporting when polygon does not know the symbol" do
      allow(RedisService).to(receive(:safe_get).with("live:TSE").and_return(nil))
      polygon_answers("404")
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSE/livedata"

      expect(response).to(have_http_status(404))
      expect(Sentry).not_to(have_received(:capture_exception))
    end
  end

  describe "GET /stocks/:symbol/companydata" do
    before { list_tickers }

    it "returns company data from cache" do
      cached = { market_cap: 800000000000, description: "Electric vehicles" }.to_json
      allow(RedisService).to(receive(:safe_get).with("company:TSLA").and_return(cached))

      get "/stocks/TSLA/companydata", headers: headers

      expect(response).to(have_http_status(200))
    end

    it "returns fallback data on service error" do
      allow(RedisService).to(receive(:safe_get).with("company:TSLA").and_return(nil))
      allow(Net::HTTP).to(receive(:get_response).and_raise(StandardError))
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSLA/companydata", headers: headers

      expect(response).to(have_http_status(503))

      body = JSON.parse(response.body)
      expect(body["market_cap"]).to(eq("N/A"))
      expect(body["description"]).to(eq("N/A"))
    end

    it "returns 404 without calling polygon for a symbol that isn't a ticker" do
      allow(RedisService).to(receive(:safe_get).with("company:BRUHH").and_return(nil))
      allow(Net::HTTP).to(receive(:new))

      get "/stocks/BRUHH/companydata", headers: headers

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body)).to(eq({"market_cap" => "N/A", "description" => "N/A"}))
      expect(Net::HTTP).not_to(have_received(:new))
    end

    it "returns 404 without reporting when polygon does not know the symbol" do
      allow(RedisService).to(receive(:safe_get).with("company:TSE").and_return(nil))
      polygon_answers("404")
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSE/companydata", headers: headers

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body)).to(eq({"market_cap" => "N/A", "description" => "N/A"}))
      expect(Sentry).not_to(have_received(:capture_exception))
    end

    it "still returns 503 and reports when polygon itself fails" do
      allow(RedisService).to(receive(:safe_get).with("company:TSE").and_return(nil))
      polygon_answers("502")
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSE/companydata", headers: headers

      expect(response).to(have_http_status(503))
      expect(Sentry).to(have_received(:capture_exception).with(an_instance_of(MarketService::ApiError)))
    end
  end

  describe "GET /stocks/:symbol/marketdata" do
    before { list_tickers }

    it "returns market data from cache" do
      cached = { open: 95, high: 110, low: 90, volume: 50000 }.to_json
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(cached))

      get "/stocks/TSLA/marketdata", headers: headers

      expect(response).to(have_http_status(200))
    end

    it "returns fallback data on service error" do
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(nil))
      allow(Net::HTTP).to(receive(:get_response).and_raise(StandardError))
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSLA/marketdata", headers: headers

      expect(response).to(have_http_status(503))

      body = JSON.parse(response.body)
      expect(body["open"]).to(eq("N/A"))
      expect(body["high"]).to(eq("N/A"))
      expect(body["low"]).to(eq("N/A"))
      expect(body["volume"]).to(eq("N/A"))
    end

    it "returns 404 without calling polygon for a symbol that isn't a ticker" do
      allow(RedisService).to(receive(:safe_get).with("market:BRUHH").and_return(nil))
      allow(Net::HTTP).to(receive(:new))

      get "/stocks/BRUHH/marketdata", headers: headers

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body)["open"]).to(eq("N/A"))
      expect(Net::HTTP).not_to(have_received(:new))
    end

    it "returns 503 and reports it without calling polygon when the ticker check fails on a miss" do
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(nil))
      allow(Ticker).to(receive(:exists?).and_raise(ActiveRecord::ConnectionNotEstablished))
      allow(Sentry).to(receive(:capture_exception))
      allow(Net::HTTP).to(receive(:new))

      get "/stocks/TSLA/marketdata", headers: headers

      expect(response).to(have_http_status(503))
      expect(JSON.parse(response.body)["open"]).to(eq("N/A"))
      expect(Sentry).to(have_received(:capture_exception).with(an_instance_of(ActiveRecord::ConnectionNotEstablished)))
      expect(Net::HTTP).not_to(have_received(:new))
    end

    it "serves a cache hit without checking the ticker, so it still answers when that check would fail" do
      cached = { open: 95, high: 110, low: 90, volume: 50000 }.to_json
      allow(RedisService).to(receive(:safe_get).with("market:TSLA").and_return(cached))
      allow(Ticker).to(receive(:find_by).and_raise(ActiveRecord::ConnectionNotEstablished))
      allow(Ticker).to(receive(:exists?).and_raise(ActiveRecord::ConnectionNotEstablished))
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSLA/marketdata", headers: headers

      expect(response).to(have_http_status(200))
      expect(JSON.parse(response.body)["open"]).to(eq(95))
    end

    it "returns 503 and reports the demo error for !BOOM, without an auth token" do
      expect(Sentry).to(receive(:capture_exception).with(instance_of(MarketService::DemoError)))

      get "/stocks/!BOOM/marketdata"

      expect(response).to(have_http_status(503))
      expect(JSON.parse(response.body)["open"]).to(eq("N/A"))
    end

    it "returns 404 without reporting when polygon does not know the symbol" do
      allow(RedisService).to(receive(:safe_get).with("market:TSE").and_return(nil))
      polygon_answers("404")
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSE/marketdata", headers: headers

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body)["open"]).to(eq("N/A"))
      expect(Sentry).not_to(have_received(:capture_exception))
    end
  end

  describe "GET /stocks/:symbol/stockprice" do
    it "returns price and open from cache" do
      allow(RedisService).to(receive(:safe_mget).with("price:TSLA", "open:TSLA").and_return(["100", "95"]))

      get "/stocks/TSLA/stockprice", headers: headers

      expect(response).to(have_http_status(200))

      body = JSON.parse(response.body)
      expect(body["price"]).to(eq("100"))
      expect(body["open"]).to(eq("95"))
    end

    it "returns fallback data when a listed ticker has no price" do
      Ticker.create!(symbol: "TSLA", name: "Tesla, Inc.", ticker_type: "CS", exchange: "XNAS", currency: "usd")
      allow(RedisService).to(receive(:safe_mget).with("price:TSLA", "open:TSLA").and_return([nil, nil]))
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSLA/stockprice", headers: headers

      expect(response).to(have_http_status(503))
      expect(Sentry).to(have_received(:capture_exception).with(an_instance_of(MarketService::ApiError)))

      body = JSON.parse(response.body)
      expect(body["price"]).to(eq("N/A"))
      expect(body["open"]).to(eq("N/A"))
    end

    it "returns 404 without reporting for a delisted ticker" do
      Ticker.create!(symbol: "TSE", name: "Trinseo PLC", ticker_type: "CS", exchange: "XNYS", currency: "usd", delisted_at: 1.day.ago)
      allow(RedisService).to(receive(:safe_mget).with("price:TSE", "open:TSE").and_return([nil, nil]))
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSE/stockprice", headers: headers

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body)).to(eq({"price" => "N/A", "open" => "N/A"}))
      expect(Sentry).not_to(have_received(:capture_exception))
    end
  end

  describe "GET /stocks/:symbol/userdata" do
    it "returns position and balance when position exists" do
      Position.create!(user_id: user.id, symbol: "TSLA", shares: 10, average_price: 100)

      get "/stocks/TSLA/userdata", headers: headers

      expect(response).to(have_http_status(200))

      body = JSON.parse(response.body)
      expect(body["position"]["shares"]).to(eq(10))
      expect(body["balance"].to_f).to(eq(10000.0))
    end

    it "returns only balance when no position exists" do
      get "/stocks/TSLA/userdata", headers: headers

      expect(response).to(have_http_status(200))

      body = JSON.parse(response.body)
      expect(body["position"]).to(be_nil)
      expect(body["balance"].to_f).to(eq(10000.0))
    end

    it "returns fallback on service error" do
      allow(PositionService).to(receive(:find_position).and_raise(StandardError))
      allow(Sentry).to(receive(:capture_exception))

      get "/stocks/TSLA/userdata", headers: headers

      expect(response).to(have_http_status(503))

      body = JSON.parse(response.body)
      expect(body["balance"]).to(eq("N/A"))
    end

    it "returns 401 without auth token" do
      get "/stocks/TSLA/userdata"

      expect(response).to(have_http_status(401))
    end
  end
end
