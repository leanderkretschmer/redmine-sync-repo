module RedmineRepoSync
  module IssuePatch
    def self.apply
      return if Issue.method_defined?(:repo_syncs)

      Issue.class_eval do
        has_many :repo_syncs,
                 class_name:  'RedmineRepoSync::RepoSync',
                 foreign_key: :issue_id,
                 dependent:   :destroy
      end
    end
  end
end
