class AddStagesToDeploys < ActiveRecord::Migration[8.0]
  def change
    add_column :deploys, :stages, :jsonb, null: false, default: {}
  end
end
