module RedmineRepoSync
  class RepoSyncsController < ApplicationController
    before_action :find_issue
    before_action :require_login
    before_action :authorize

    def new
      @repo_sync = RepoSync.new(auth_type: 'none', status: 'pending')
    end

    def create
      description_action = params[:description_action].presence || 'replace'

      @repo_sync = RepoSync.new(repo_sync_params)
      @repo_sync.issue_id   = @issue.id
      @repo_sync.project_id = @project.id

      unless @repo_sync.valid?
        render :new
        return
      end

      @repo_sync.save!

      begin
        @repo_sync.perform_sync!(User.current, description_action: description_action)
        flash[:notice] = l(:notice_repo_sync_success,
                           repo: @repo_sync.repo_name,
                           default: "Repository '#{@repo_sync.repo_name}' synced successfully.")
        redirect_to issue_path(@issue)
      rescue => e
        @repo_sync.destroy rescue nil
        flash.now[:error] = l(:error_repo_sync_failed,
                               message: e.message,
                               default: "Repo sync failed: #{e.message}")
        render :new
      end
    end

    private

    def find_issue
      @issue   = Issue.find(params[:issue_id])
      @project = @issue.project
    rescue ActiveRecord::RecordNotFound
      render_404
    end

    def repo_sync_params
      permitted = params.require(:repo_sync).permit(:url, :auth_type, :auth_username, :auth_secret)
      # Clear secret when blank so the setter's guard clause fires
      permitted.delete(:auth_secret) if permitted[:auth_secret].blank?
      permitted
    end
  end
end
