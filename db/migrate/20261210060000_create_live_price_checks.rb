class CreateLivePriceChecks < ActiveRecord::Migration[8.1]
  def change
    create_table :live_price_checks do |t|
      t.uuid     :run_id,       null: false
      t.datetime :published_at, null: false
      t.integer  :round_trip_ms

      t.index :run_id, unique: true
      t.index :published_at
    end
  end
end
