class LivePriceCheck < ApplicationRecord
  def self.published(run_id, at:)
    insert({ run_id: run_id, published_at: at }, unique_by: :run_id)
  end

  def self.received(run_id, round_trip_ms)
    where(run_id: run_id).update_all(round_trip_ms: round_trip_ms).positive?
  end
end
