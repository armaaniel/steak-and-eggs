require 'rails_helper'

RSpec.describe("numeric columns") do
  let(:connection) { ActiveRecord::Base.connection }

  it("all have a check constraint that rejects NaN") do
    columns = connection.select_rows(<<~SQL)
      select table_name, column_name
      from information_schema.columns
      where table_schema = 'public' and data_type = 'numeric'
    SQL

    checks = connection.select_rows(<<~SQL).group_by(&:first).transform_values { |rows| rows.map(&:last) }
      select conrelid::regclass::text, pg_get_constraintdef(oid)
      from pg_constraint
      where contype = 'c'
    SQL

    unguarded = columns.reject do |table, column|
      checks.fetch(table, []).any? { |check| check.include?("#{column} <> 'NaN'::numeric") }
    end

    expect(columns.size).to(eq(10))
    expect(unguarded).to(eq([]))
  end

  it("rejects NaN written with raw SQL") do
    user = create(:user)

    expect {
      ActiveRecord::Base.transaction(requires_new: true) do
        connection.execute("UPDATE users SET balance = 'NaN' WHERE id = #{user.id}")
      end
    }.to(raise_error(ActiveRecord::StatementInvalid, /balance_not_nan/))

    expect(user.reload.balance).to(eq(10000))
  end

  it("still allows NULL in nullable numeric columns") do
    user = create(:user)

    transaction = Transaction.create!(symbol: "USD", quantity: 1, value: 100, transaction_type: "Deposit", user: user, market_price: 1)

    expect(transaction.reload.realized_pnl).to(be_nil)
    expect(transaction.average_price).to(be_nil)
  end
end
