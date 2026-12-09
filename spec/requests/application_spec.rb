require 'rails_helper'

RSpec.describe("Authentication", type: :request) do
  let(:user) { create(:user) }

  describe "verify_token" do
    it "authenticates with valid JWT" do
      allow(RedisService).to(receive(:safe_get).and_return(nil))
      allow(RedisService).to(receive(:safe_setex))

      get "/portfoliodata", headers: auth_headers(user)

      expect(response).to(have_http_status(200))
    end

    it "returns 401 when token is missing" do
      get "/portfoliodata"

      expect(response).to(have_http_status(401))
      expect(JSON.parse(response.body)["error"]).to(eq("No Token"))
    end

    it "returns 401 when token is malformed" do
      get "/portfoliodata", headers: { "authToken" => "garbage.token.here" }

      expect(response).to(have_http_status(401))
      expect(JSON.parse(response.body)["error"]).to(eq("Authentication failed"))
    end

    it "returns 401 when token is signed with wrong secret" do
      token = JWT.encode({ user_id: user.id }, "wrong_secret", 'HS256')

      get "/portfoliodata", headers: { "authToken" => token }

      expect(response).to(have_http_status(401))
      expect(JSON.parse(response.body)["error"]).to(eq("Authentication failed"))
    end

    it "returns 401 when user no longer exists" do
      token = JWT.encode({ user_id: 99999 }, Rails.application.secret_key_base, 'HS256')

      get "/portfoliodata", headers: { "authToken" => token }

      expect(response).to(have_http_status(401))
    end

    it "returns 503 instead of 401 when the user can't be loaded, so a database failure doesn't log anyone out" do
      allow(User).to(receive(:select).and_raise(ActiveRecord::ConnectionNotEstablished))
      allow(Sentry).to(receive(:capture_exception))

      get "/portfoliodata", headers: auth_headers(user)

      expect(response).to(have_http_status(503))
      expect(JSON.parse(response.body)["error"]).to(eq("Service temporarily unavailable"))
      expect(Sentry).to(have_received(:capture_exception).with(instance_of(ActiveRecord::ConnectionNotEstablished)))
    end

    context "with a real cache" do
      let(:store) { ActiveSupport::Cache::MemoryStore.new }

      before do
        allow(Rails).to(receive(:cache).and_return(store))
        allow(RedisService).to(receive(:safe_get).and_return(nil))
        allow(RedisService).to(receive(:safe_setex))
      end

      it "loads only the user's id and balance, so the password hash is never read" do
        statements = []
        record = ->(*, payload) { statements << payload[:sql] if payload[:name] == "User Load" }
        ActiveSupport::Notifications.subscribed(record, "sql.active_record") do
          get "/portfoliodata", headers: auth_headers(user)
        end

        expect(response).to(have_http_status(200))
        expect(statements).to(eq(['SELECT "users"."id", "users"."balance" FROM "users" WHERE "users"."id" = $1 LIMIT $2']))
      end

      it "loads the user on every request and caches nothing" do
        get "/portfoliodata", headers: auth_headers(user)

        loads = []
        record = ->(*, payload) { loads << payload[:name] if payload[:name] == "User Load" }
        ActiveSupport::Notifications.subscribed(record, "sql.active_record") do
          get "/stocks/TSLA/userdata", headers: auth_headers(user)
        end

        expect(response).to(have_http_status(200))
        expect(JSON.parse(response.body)["balance"]).to(eq(user.balance.to_s))
        expect(loads).to(eq(["User Load"]))
        expect(store.read("user:#{user.id}")).to(be_nil)
      end

      it "shows the balance a trade just left, even after a request that loaded it before the trade committed" do
        user.update!(balance: "355.10")
        loaded_before_the_trade = User.select(:id, :balance).find(user.id)

        user.update!(balance: 0)
        CacheService.invalidate_user(user_id: user.id)

        allow(User).to(receive(:select).with(:id, :balance).and_return(instance_double(ActiveRecord::Relation, find: loaded_before_the_trade)))
        get "/portfoliodata", headers: auth_headers(user)
        allow(User).to(receive(:select).and_call_original)

        get "/portfoliodata", headers: auth_headers(user)

        expect(JSON.parse(response.body)["balance"]).to(eq("0.0"))
      end
    end
  end
end

RSpec.describe("Request errors", type: :request) do
  let(:user) { create(:user) }

  def request_payload
    payloads = []
    record = ->(*, payload) { payloads << payload }
    ActiveSupport::Notifications.subscribed(record, "process_action.action_controller") { yield }
    payloads.last
  end

  it "records the class, location and sentry event of a reported error" do
    Ticker.create!(symbol: "TSLA", name: "Tesla, Inc.", ticker_type: "CS", exchange: "NASDAQ", currency: "USD")
    allow(RedisService).to(receive(:safe_get).and_return(nil))
    allow(Sentry).to(receive(:capture_exception).and_return(instance_double(Sentry::ErrorEvent, event_id: "abc123")))

    payload = request_payload { post "/stocks/TSLA/buy", params: { quantity: 1 }, headers: auth_headers(user) }

    expect(response).to(have_http_status(503))
    expect(payload).to(include(error_class: "StandardError", sentry_event_id: "abc123"))
    expect(payload[:error_location]).to(start_with("app/services/market_service.rb"))
  end

  it "records an expected error without reporting it to sentry" do
    allow(MarketService).to(receive(:chartdata).and_raise(MarketService::NotFoundError))
    expect(Sentry).not_to(receive(:capture_exception))

    payload = request_payload { get "/stocks/ZZZZ/chartdata", headers: auth_headers(user) }

    expect(response).to(have_http_status(404))
    expect(payload).to(include(error_class: "MarketService::NotFoundError", sentry_event_id: nil))
  end

  it "records a rejected token without reporting it to sentry" do
    expect(Sentry).not_to(receive(:capture_exception))

    token = JWT.encode({ user_id: user.id }, "wrong_secret", 'HS256')

    payload = request_payload { get "/portfoliodata", headers: { "authToken" => token } }

    expect(response).to(have_http_status(401))
    expect(payload).to(include(error_class: "JWT::VerificationError", sentry_event_id: nil))
    expect(payload[:error_location]).to(start_with("app/controllers/application_controller.rb"))
  end

  it "adds no error fields to a successful request" do
    allow(RedisService).to(receive(:safe_get).and_return(nil))
    allow(RedisService).to(receive(:safe_setex))

    payload = request_payload { get "/search", params: { q: "TSL" } }

    expect(response).to(have_http_status(200))
    expect(payload.keys).not_to(include(:error_class, :error_location, :sentry_event_id))
  end
end

RSpec.describe("Application", type: :request) do
  describe "GET /" do
    it "returns health check" do
      get "/"

      expect(response).to(have_http_status(200))

      body = JSON.parse(response.body)
      expect(body["status"]).to(eq("ok"))
      expect(body["time"]).to(be_present)
    end

    it "says which commit is running, so a deploy can be checked from outside" do
      allow(ENV).to(receive(:[]).and_call_original)
      allow(ENV).to(receive(:[]).with("GIT_SHA").and_return("97113a8c2f4e5b6a7d8e9f0a1b2c3d4e5f6a7b8c"))

      get "/"

      expect(JSON.parse(response.body)["version"]).to(eq("97113a8c2f4e5b6a7d8e9f0a1b2c3d4e5f6a7b8c"))
    end
  end

  describe "catch-all route" do
    it "returns 404 for unknown routes" do
      get "/nonexistent/route"

      expect(response).to(have_http_status(404))
      expect(JSON.parse(response.body)["error"]).to(eq("Not Found"))
    end
  end

end
