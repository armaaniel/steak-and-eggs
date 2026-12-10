module Types
  class LivePriceCheckType < Types::BaseObject
    field(:published_at, GraphQL::Types::ISO8601DateTime, null: false, description: 'when rails published the test price, on its own clock')
    field(:round_trip_ms, Integer, description: "from the canary asking for the price to it arriving over the websocket, on the canary's clock; null until the canary says it arrived")
  end
end
