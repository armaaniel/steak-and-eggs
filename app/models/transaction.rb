class Transaction < ApplicationRecord
  class IdempotencyKeyReusedError < StandardError; end

  belongs_to(:user)
  validates(:quantity, :value, :transaction_type, :symbol, presence: true)
  validates(:quantity, :value, numericality: { greater_than: 0 })
  validates(:market_price, numericality: { greater_than_or_equal_to: 0 })
  
  enum(:transaction_type, {

    Deposit:0,
    Withdraw:1,
    Buy:2,
    Sell:3

  })

  def self.for_idempotency_key(user_id:, key:, **request)
    return nil if key.nil?

    earlier = find_by(user_id: user_id, idempotency_key: key)
    return nil if earlier.nil?
    raise(IdempotencyKeyReusedError) unless request.all? { |attribute, value| earlier.public_send(attribute) == value }

    earlier
  end

  def self.get(user_id:)
    ActiveSupport::Notifications.instrument("Transaction.get.datacat") do
      cached = RedisService.safe_get("activity:#{user_id}")

      if cached
        return cached
      end

      data = Transaction.where(user_id: user_id).order(created_at: :desc)

      values = data.map do |transaction|
        {id: transaction.id, value: transaction.value, quantity: transaction.quantity, symbol: transaction.symbol,
          transaction_type: transaction.transaction_type, date: transaction.created_at.strftime("%m/%d/%Y %I:%M %p"),
          market_price:transaction.market_price, realized_pnl:transaction.realized_pnl, average_price:transaction.average_price}
      end

      RedisService.safe_setex("activity:#{user_id}", 6.hours.to_i, values.to_json)

      values
    end
  end
end
