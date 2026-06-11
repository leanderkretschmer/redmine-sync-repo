require 'redmine'
require_relative 'lib/redmine_repo_sync'

Redmine::Plugin.register :redmine_repo_sync do
  name        'Redmine Repo Sync'
  author      'Leander Kretschmer'
  description 'Syncs Git repositories into tickets: README → description, other .md → comments, subdirs → sub-tickets.'
  version     '1.0.0'

  requires_redmine version_or_higher: '6.0'

  project_module :repo_sync do
    permission :manage_repo_syncs, { 'redmine_repo_sync/repo_syncs' => [:new, :create] }, require: :member
  end
end

ActiveSupport::Reloader.to_prepare do
  RedmineRepoSync::IssuePatch.apply
end
