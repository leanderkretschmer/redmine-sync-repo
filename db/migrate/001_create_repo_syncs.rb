class CreateRepoSyncs < ActiveRecord::Migration[7.0]
  def change
    create_table :repo_syncs do |t|
      t.integer  :issue_id,     null: false
      t.integer  :project_id,   null: false
      t.text     :url,          null: false
      t.string   :auth_type,    null: false, default: 'none'
      t.string   :auth_username
      t.text     :auth_secret   # encrypted
      t.string   :repo_name
      t.string   :status,       null: false, default: 'pending'
      t.text     :error_message
      t.datetime :last_synced_at
      t.timestamps null: false
    end

    add_index :repo_syncs, :issue_id
    add_index :repo_syncs, :project_id
  end
end
