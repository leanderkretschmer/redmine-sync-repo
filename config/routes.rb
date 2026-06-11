RedmineApp::Application.routes.draw do
  get  '/issues/:issue_id/repo_syncs/new',
       to:  'redmine_repo_sync/repo_syncs#new',
       as:  :new_issue_repo_sync

  post '/issues/:issue_id/repo_syncs',
       to:  'redmine_repo_sync/repo_syncs#create',
       as:  :issue_repo_syncs
end
