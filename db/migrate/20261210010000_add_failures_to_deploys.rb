class AddFailuresToDeploys < ActiveRecord::Migration[8.0]
  def change
    add_column :deploys, :failures, :jsonb, null: false, default: {}
  end
end
