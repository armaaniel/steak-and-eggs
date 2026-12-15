require 'rails_helper'

RSpec.describe("transactions.idempotency_key") do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }

  def deposit(user, key)
    Transaction.create!(symbol: "USD", quantity: 1, value: 100, transaction_type: "Deposit", user: user, market_price: 1, idempotency_key: key)
  end

  it("rejects a second row with the same key for the same user, without going through the services") do
    key = SecureRandom.uuid
    deposit(user, key)

    expect {
      ActiveRecord::Base.transaction(requires_new: true) { deposit(user, key) }
    }.to(raise_error(ActiveRecord::RecordNotUnique))

    expect(Transaction.where(user: user, idempotency_key: key).count).to(eq(1))
  end

  it("allows the same key for a different user") do
    key = SecureRandom.uuid
    deposit(user, key)

    expect { deposit(other_user, key) }.not_to(raise_error)
  end

  it("allows any number of rows without a key") do
    3.times { deposit(user, nil) }

    expect(Transaction.where(user: user, idempotency_key: nil).count).to(eq(3))
  end
end
