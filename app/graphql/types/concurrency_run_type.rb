module Types
  class ConcurrencyRunType < Types::BaseObject
    field(:run_id, ID, null: false)
    field(:symbol, String, null: false)
    field(:shares, Integer, null: false, description: 'shares the account was funded for')
    field(:price, String, null: false)
    field(:price_after, String, null: false, description: 'the price when the run ended, which has to match for the result to be exact')
    field(:deposit, String, null: false)
    field(:started_at, GraphQL::Types::ISO8601DateTime, null: false)
    field(:ended_at, GraphQL::Types::ISO8601DateTime, null: false)
    field(:bursts, [Types::ConcurrencyBurstType], null: false)

    def price
      object.price.to_s('F')
    end

    def price_after
      object.price_after.to_s('F')
    end

    def deposit
      object.deposit.to_s('F')
    end
  end
end
