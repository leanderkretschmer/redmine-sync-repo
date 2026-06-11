module RedmineRepoSync
  module IssuePatch
    def self.apply
      Issue.include(InstanceMethods) unless Issue < InstanceMethods
    end

    module InstanceMethods
      def self.included(base)
        base.has_many :repo_syncs,
                      class_name: 'RedmineRepoSync::RepoSync',
                      foreign_key: :issue_id,
                      dependent: :destroy
      end
    end
  end
end
