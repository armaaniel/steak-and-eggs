require 'rails_helper'

RSpec.describe("Users", type: :request) do
  let(:user) { create(:user) }
  let(:headers) { auth_headers(user) }

  describe "POST /signup" do
    it "creates user and returns JWT" do
      post "/signup", params: { username: "newuser", password: "password123" }
      
      expect(response).to(have_http_status(200))

      body = JSON.parse(response.body)
      expect(body["token"]).to(be_present)

      decoded = JWT.decode(body["token"], Rails.application.secret_key_base, true, algorithm: 'HS256')
      created_user = User.find(decoded[0]["user_id"])
      expect(created_user.username).to(eq("newuser"))
    end

    it "creates initial portfolio record on signup" do
      post "/signup", params: { username: "newuser", password: "password123" }

      body = JSON.parse(response.body)
      decoded = JWT.decode(body["token"], Rails.application.secret_key_base, true, algorithm: 'HS256')

      record = PortfolioRecord.find_by(user_id: decoded[0]["user_id"])
      expect(record).to(be_present)
      expect(record.portfolio_value).to(eq(0))
    end

    it "returns 422 on duplicate username" do
      create(:user, username: "taken")

      post "/signup", params: { username: "taken", password: "password123" }

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(include("Username has been taken"))
    end

    it "returns 422 on duplicate username case insensitive" do
      create(:user, username: "taken")

      post "/signup", params: { username: "TAKEN", password: "password123" }

      expect(response).to(have_http_status(422))
    end
  end

  describe "POST /login" do
    it "returns JWT on valid credentials" do
      post "/login", params: { username: user.username, password: "password123" }

      expect(response).to(have_http_status(200))

      body = JSON.parse(response.body)
      expect(body["token"]).to(be_present)

      decoded = JWT.decode(body["token"], Rails.application.secret_key_base, true, algorithm: 'HS256')
      expect(decoded[0]["user_id"]).to(eq(user.id))
    end

    it "is case insensitive on username" do
      post "/login", params: { username: user.username.upcase, password: "password123" }

      expect(response).to(have_http_status(200))
      expect(JSON.parse(response.body)["token"]).to(be_present)
    end

    it "returns 401 on wrong password" do
      post "/login", params: { username: user.username, password: "wrong" }

      expect(response).to(have_http_status(401))
      expect(JSON.parse(response.body)["error"]).to(be_present)
    end

    it "returns 401 for nonexistent user" do
      post "/login", params: { username: "nobody", password: "password123" }

      expect(response).to(have_http_status(401))
    end
  end

  describe "POST /deposit" do
    before do
      allow(PositionService).to(receive(:get_aum).and_return({ aum: 10500 }))
      allow(CacheService).to(receive(:invalidate_user))
    end

    it "returns 200 on valid deposit" do
      post "/deposit", params: { amount: "500" }, headers: headers

      expect(response).to(have_http_status(200))
      expect(user.reload.balance).to(eq(10500))
    end

    it "accepts an amount with 2 decimal places" do
      post "/deposit", params: { amount: "500.25" }, headers: headers

      expect(response).to(have_http_status(200))
      expect(user.reload.balance).to(eq(BigDecimal("10500.25")))
    end

    it "returns 422 when amount has more than 2 decimal places" do
      post "/deposit", params: { amount: "1.00005" }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Amount can have at most 2 decimal places"))
      expect(user.reload.balance).to(eq(10000))
      expect(Transaction.where(user: user).count).to(eq(0))
    end

    it "returns 422 when amount is zero" do
      post "/deposit", params: { amount: "0" }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid amount"))
    end

    it "returns 422 when amount is negative" do
      post "/deposit", params: { amount: "-100" }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid amount"))
    end

    it "returns 422 when amount is missing" do
      post "/deposit", params: {}, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid amount"))
    end

    it "returns 422 for amounts that aren't finite numbers, without reporting an error" do
      expect(Sentry).not_to(receive(:capture_exception))

      ["NaN", "Infinity", "abc"].each do |amount|
        post "/deposit", params: { amount: amount }, headers: headers

        expect(response).to(have_http_status(422))
        expect(JSON.parse(response.body)["error"]).to(eq("Invalid amount"))
      end

      expect(user.reload.balance).to(eq(10000))
      expect(Transaction.where(user: user).count).to(eq(0))
    end

    it "deposits once when the same idempotency key is sent twice" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      2.times { post "/deposit", params: { amount: "500" }, headers: retry_headers }

      expect(response).to(have_http_status(200))
      expect(user.reload.balance).to(eq(10500))
      expect(Transaction.where(user: user, transaction_type: "Deposit").count).to(eq(1))
    end

    it "returns 422 without depositing when an idempotency key comes back with a different amount" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      post "/deposit", params: { amount: "500" }, headers: retry_headers
      post "/deposit", params: { amount: "600" }, headers: retry_headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("This idempotency key was already used for a different request"))
      expect(user.reload.balance).to(eq(10500))
    end

    it "returns 422 without depositing when the idempotency key isn't a UUID" do
      post "/deposit", params: { amount: "500" }, headers: headers.merge("Idempotency-Key" => "not-a-uuid")

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid idempotency key"))
      expect(Transaction.where(user: user)).to(be_empty)
    end

    it "treats deposits without a key, or with different keys, as separate deposits" do
      2.times { post "/deposit", params: { amount: "100" }, headers: headers }
      2.times { post "/deposit", params: { amount: "100" }, headers: headers.merge("Idempotency-Key" => SecureRandom.uuid) }

      expect(user.reload.balance).to(eq(10400))
    end

    it "returns 401 without auth token" do
      post "/deposit", params: { amount: "500" }

      expect(response).to(have_http_status(401))
    end
  end

  describe "DELETE /delete_account" do
    before do
      allow(CacheService).to(receive(:invalidate_user))
    end

    it "returns 200 and destroys user" do
      delete "/delete_account", headers: headers

      expect(response).to(have_http_status(200))
      expect(User.find_by(id: user.id)).to(be_nil)
    end

    it "returns 401 without auth token" do
      delete "/delete_account"

      expect(response).to(have_http_status(401))
    end
  end

  describe "POST /change_password" do
    it "returns 200 on valid password change" do
      post "/change_password", params: { new_password: "newpass456" }, headers: headers

      expect(response).to(have_http_status(200))
      expect(UserService.authenticate(username: user.username, password: "newpass456")).to(be_truthy)
    end

    it "returns 422 when new_password is missing" do
      post "/change_password", params: {}, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(include("required"))
    end

    it "returns 401 without auth token" do
      post "/change_password", params: { new_password: "newpass456" }

      expect(response).to(have_http_status(401))
    end
  end

  describe "POST /withdraw" do
    before do
      allow(PositionService).to(receive(:get_aum).and_return({ aum: 9500 }))
      allow(CacheService).to(receive(:invalidate_user))
    end

    it "returns 200 on valid withdrawal" do
      post "/withdraw", params: { amount: "500" }, headers: headers

      expect(response).to(have_http_status(200))
      expect(user.reload.balance).to(eq(9500))
    end

    it "returns 422 when amount has more than 2 decimal places" do
      post "/withdraw", params: { amount: "1.00005" }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Amount can have at most 2 decimal places"))
      expect(user.reload.balance).to(eq(10000))
      expect(Transaction.where(user: user).count).to(eq(0))
    end

    it "returns 422 when amount is zero" do
      post "/withdraw", params: { amount: "0" }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid amount"))
    end

    it "returns 422 when amount is negative" do
      post "/withdraw", params: { amount: "-100" }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid amount"))
    end

    it "returns 422 for amounts that aren't finite numbers, without reporting an error" do
      expect(Sentry).not_to(receive(:capture_exception))

      ["NaN", "Infinity", "abc"].each do |amount|
        post "/withdraw", params: { amount: amount }, headers: headers

        expect(response).to(have_http_status(422))
        expect(JSON.parse(response.body)["error"]).to(eq("Invalid amount"))
      end

      expect(user.reload.balance).to(eq(10000))
      expect(Transaction.where(user: user).count).to(eq(0))
    end

    it "returns 422 when withdrawing more than balance" do
      post "/withdraw", params: { amount: "20000" }, headers: headers

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(include("failed"))
    end

    it "withdraws once when the same idempotency key is sent twice" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      2.times { post "/withdraw", params: { amount: "500" }, headers: retry_headers }

      expect(response).to(have_http_status(200))
      expect(user.reload.balance).to(eq(9500))
      expect(Transaction.where(user: user, transaction_type: "Withdraw").count).to(eq(1))
    end

    it "answers a retry of a withdrawal that emptied the account with success, not a failure" do
      retry_headers = headers.merge("Idempotency-Key" => SecureRandom.uuid)

      2.times { post "/withdraw", params: { amount: "10000" }, headers: retry_headers }

      expect(response).to(have_http_status(200))
      expect(user.reload.balance).to(eq(0))
    end

    it "returns 422 without withdrawing when a deposit's idempotency key comes back as a withdrawal" do
      key = SecureRandom.uuid
      Transaction.create!(user: user, symbol: "USD", quantity: 1, value: 500, transaction_type: "Deposit", market_price: 1, idempotency_key: key)

      post "/withdraw", params: { amount: "500" }, headers: headers.merge("Idempotency-Key" => key)

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("This idempotency key was already used for a different request"))
      expect(user.reload.balance).to(eq(10000))
    end

    it "returns 422 without withdrawing when the idempotency key isn't a UUID" do
      post "/withdraw", params: { amount: "500" }, headers: headers.merge("Idempotency-Key" => "not-a-uuid")

      expect(response).to(have_http_status(422))
      expect(JSON.parse(response.body)["error"]).to(eq("Invalid idempotency key"))
      expect(Transaction.where(user: user)).to(be_empty)
    end

    it "returns 401 without auth token" do
      post "/withdraw", params: { amount: "500" }

      expect(response).to(have_http_status(401))
    end
  end
end
