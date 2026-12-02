module Types
  class ConcurrencyBurstType < Types::BaseObject
    field(:side, String, null: false, description: 'buy or sell')
    field(:sent, Integer, null: false)
    field(:filled, Integer, null: false)
    field(:rejected, Integer, null: false)
    field(:errors, Integer, null: false, description: 'anything but a fill or a rejection, like a deadlock or a timeout')
    field(:balance, String, description: 'the balance the app showed after the burst')
    field(:ledger_balance, String, description: 'deposits minus withdrawals minus buys plus sells, from every recorded transaction')
    field(:ledger_matches, Boolean, null: false)
    field(:shares_after, Integer)
    field(:sent_within_ms, Integer, description: 'from the first order sent to the last')
    field(:settled_ms, Integer, description: 'from the first order sent to the last answer')
    field(:orders, [Types::ConcurrencyOrderType], null: false, description: 'in the order each got the account lock')
  end
end
