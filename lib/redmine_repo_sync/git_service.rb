require 'open3'
require 'tmpdir'
require 'tempfile'
require 'fileutils'
require 'uri'
require 'shellwords'
require 'timeout'

module RedmineRepoSync
  class GitService
    CLONE_TIMEOUT = 120

    def initialize(repo_sync)
      @repo_sync = repo_sync
    end

    def sync!(current_user, description_action: 'replace')
      Dir.mktmpdir('repo_sync_') do |tmpdir|
        clone_repo!(tmpdir)
        branch   = detect_branch(tmpdir)
        base_url = web_base_url(@repo_sync.url)
        process_structure!(tmpdir, current_user,
                           branch:             branch,
                           base_url:           base_url,
                           description_action: description_action)
      end
    end

    private

    # ── Cloning ──────────────────────────────────────────────────────────────

    def clone_repo!(dest_dir)
      case @repo_sync.auth_type
      when 'https' then clone_https!(dest_dir)
      when 'ssh'   then clone_ssh!(dest_dir)
      else              run_clone!(@repo_sync.url, dest_dir)
      end
    end

    def clone_https!(dest_dir)
      url      = @repo_sync.url.to_s.strip
      username = @repo_sync.auth_username.to_s
      password = @repo_sync.auth_secret.to_s

      if username.present? && password.present?
        begin
          uri          = URI.parse(url)
          uri.user     = URI.encode_www_form_component(username)
          uri.password = URI.encode_www_form_component(password)
          run_clone!(uri.to_s, dest_dir)
        rescue URI::InvalidURIError => e
          raise "Invalid repository URL: #{e.message}"
        end
      else
        run_clone!(url, dest_dir)
      end
    end

    def clone_ssh!(dest_dir)
      ssh_key = @repo_sync.auth_secret.to_s

      if ssh_key.present?
        key_file = Tempfile.new(['repo_sync_key'])
        begin
          key_file.chmod(0600)
          key_file.write(ssh_key)
          key_file.flush
          key_file.close

          ssh_cmd = "ssh -i #{Shellwords.escape(key_file.path)}" \
                    " -o StrictHostKeyChecking=no" \
                    " -o UserKnownHostsFile=/dev/null" \
                    " -o BatchMode=yes"
          run_clone!(@repo_sync.url, dest_dir, env: { 'GIT_SSH_COMMAND' => ssh_cmd })
        ensure
          key_file.unlink rescue nil
        end
      else
        run_clone!(@repo_sync.url, dest_dir)
      end
    end

    def run_clone!(url, dest_dir, env: {})
      FileUtils.rm_rf(dest_dir)

      base_env = {
        'GIT_TERMINAL_PROMPT' => '0',
        'GIT_ASKPASS'         => 'echo'
      }

      cmd = ['git', 'clone', '--depth', '1', '--quiet', '--', url, dest_dir]

      Timeout.timeout(CLONE_TIMEOUT) do
        _out, err, status = Open3.capture3(base_env.merge(env), *cmd)
        unless status.success?
          safe_err = err.to_s
                        .gsub(%r{https?://[^@\s]+@}, 'https://<credentials>@')
                        .strip
          raise "Git clone failed: #{safe_err.presence || 'unknown error'}"
        end
      end
    rescue Timeout::Error
      raise "Repository clone timed out after #{CLONE_TIMEOUT}s"
    rescue Errno::ENOENT
      raise 'git is not installed or not in PATH'
    end

    # ── Structure processing ─────────────────────────────────────────────────

    def process_structure!(repo_dir, current_user, branch:, base_url:, description_action:)
      issue     = Issue.find(@repo_sync.issue_id)
      repo_user = @repo_sync.find_repo_user || current_user

      root_files = find_md_files(repo_dir, recursive: false)
      subdirs    = md_subdirs(repo_dir)

      index = build_root_index(base_url, branch, root_files, subdirs, repo_dir)

      if issue.description.present? && description_action == 'comment'
        add_comment!(issue, repo_user, index)
      else
        issue.init_journal(current_user,
                           I18n.t('repo_sync.description_set',
                                  default: 'Repository index created via Repo Sync.'))
        issue.description = index
        issue.save!
      end

      subdirs.each do |subdir_name|
        subdir_path = File.join(repo_dir, subdir_name)
        md_files    = find_md_files(subdir_path, recursive: true)
        next if md_files.empty?

        sub_desc = build_subdir_index(base_url, branch, subdir_name, md_files, repo_dir)

        sub_issue = Issue.new(
          project:     issue.project,
          tracker:     issue.tracker,
          subject:     subdir_name.truncate(255),
          description: sub_desc,
          author:      current_user,
          status:      issue.status,
          priority:    issue.priority
        )
        sub_issue.parent_id = issue.id
        sub_issue.save!
      end
    end

    # ── Index builders ────────────────────────────────────────────────────────

    def build_root_index(base_url, branch, root_files, subdir_names, repo_dir)
      lines = []

      repo_label = base_url.present? ? "[#{@repo_sync.repo_name}](#{base_url})" : @repo_sync.repo_name
      lines << "**Repository:** #{repo_label}  "
      lines << "**Branch:** `#{branch}`"
      lines << ''

      if root_files.any?
        lines << '**Files:**'
        root_files.each do |f|
          rel = rel_path(repo_dir, f)
          lines << "- #{link_or_path(base_url, branch, rel)}"
        end
        lines << ''
      end

      if subdir_names.any?
        lines << '**Directories:**'
        subdir_names.each { |n| lines << "- `#{n}/`" }
      end

      lines.join("\n")
    end

    def build_subdir_index(base_url, branch, subdir_name, md_files, repo_dir)
      lines = ["**Files in `#{subdir_name}/`:**", '']
      md_files.each do |f|
        rel          = rel_path(repo_dir, f)
        display_name = rel.sub(/\A#{Regexp.escape(subdir_name)}\//, '')
        lines << "- #{link_or_path(base_url, branch, rel, display_name)}"
      end
      lines.join("\n")
    end

    # ── URL helpers ───────────────────────────────────────────────────────────

    # Reads HEAD ref from the shallow clone.
    def detect_branch(repo_dir)
      out, _err, status = Open3.capture3('git', '-C', repo_dir, 'rev-parse', '--abbrev-ref', 'HEAD')
      status.success? ? (out.strip.presence || 'main') : 'main'
    rescue
      'main'
    end

    # Converts any git remote URL to the HTTPS web base URL (no .git suffix,
    # no credentials).
    def web_base_url(git_url)
      url = git_url.to_s.strip
      # SSH form: git@github.com:user/repo.git  or  user@host:path/repo.git
      if url.match(/\A[\w][\w.-]*@([^:]+):(.+)\z/)
        host = Regexp.last_match(1)
        path = Regexp.last_match(2).sub(/\.git\z/, '')
        "https://#{host}/#{path}"
      else
        begin
          uri          = URI.parse(url)
          uri.user     = nil
          uri.password = nil
          uri.path     = uri.path.to_s.sub(/\.git\z/, '')
          uri.to_s
        rescue URI::InvalidURIError
          ''
        end
      end
    end

    # Returns the URL to a specific file in the web UI.
    # GitLab uses /-/blob/, GitHub/Gitea/Forgejo use /blob/.
    def file_web_url(base_url, branch, relative_path)
      return '' if base_url.blank?
      blob = base_url =~ /gitlab/i ? '/-/blob/' : '/blob/'
      "#{base_url}#{blob}#{branch}/#{relative_path}"
    end

    # Returns a Markdown link for the file, or a plain inline-code path as
    # fallback when no base URL is available.
    def link_or_path(base_url, branch, relative_path, display_name = nil)
      label = display_name.presence || File.basename(relative_path)
      url   = file_web_url(base_url, branch, relative_path)
      url.present? ? "[#{label}](#{url})" : "`#{relative_path}`"
    end

    def rel_path(repo_dir, absolute_path)
      absolute_path.sub("#{repo_dir}/", '')
    end

    # ── File finders ──────────────────────────────────────────────────────────

    def find_md_files(dir, recursive: false)
      pattern = recursive ? "#{dir}/**/*.md" : "#{dir}/*.md"
      Dir.glob(pattern, File::FNM_CASEFOLD)
         .select { |f| File.file?(f) }
         .sort
    end

    # Returns subdirectory names (one level deep) that contain at least one
    # .md file somewhere underneath them.
    def md_subdirs(repo_dir)
      Dir.glob("#{repo_dir}/*/")
         .select { |d| File.directory?(d) }
         .map    { |d| File.basename(d) }
         .reject { |n| n.start_with?('.') || n == '.git' }
         .select { |n| find_md_files(File.join(repo_dir, n), recursive: true).any? }
         .sort
    end

    def add_comment!(issue, user, notes)
      Journal.create!(
        journalized: issue,
        user:        user,
        notes:       notes,
        created_on:  Time.current
      )
    end
  end
end
