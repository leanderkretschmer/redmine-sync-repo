module RedmineRepoSync
  class ViewHooks < Redmine::Hook::ViewListener
    render_on :view_issues_show_details_bottom, partial: 'redmine_repo_sync/repo_syncs/sidebar'
  end
end
