require 'open3'
require 'tmpdir'
require 'tempfile'
require 'fileutils'
require 'uri'
require 'shellwords'
require 'timeout'

module RedmineRepoSync
  class GitService
    MAX_FILE_SIZE   = 2 * 1024 * 1024  # 2 MB per file
    CLONE_TIMEOUT   = 120               # seconds

    def initialize(repo_sync)
      @repo_sync = repo_sync
    end

    # Returns :ok on success, or raises.
    def sync!(current_user, description_action: 'replace')
      Dir.mktmpdir('repo_sync_') do |tmpdir|
        clone_repo!(tmpdir)
        process_files!(tmpdir, current_user, description_action: description_action)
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
      # mktmpdir already creates the dir; git clone needs it absent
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

    # ── File Processing ───────────────────────────────────────────────────────

    def process_files!(repo_dir, current_user, description_action:)
      issue     = Issue.find(@repo_sync.issue_id)
      repo_user = @repo_sync.find_repo_user || current_user

      process_root!(repo_dir, issue, current_user, repo_user, description_action: description_action)
      process_subdirs!(repo_dir, issue, current_user, repo_user)
    end

    def process_root!(repo_dir, issue, current_user, repo_user, description_action:)
      readme = find_readme(repo_dir)

      if readme
        content = safe_read(readme)

        if issue.description.present?
          if description_action == 'comment'
            add_comment!(issue, repo_user, "**README**\n\n#{content}")
          else
            # replace
            issue.init_journal(current_user,
                               I18n.t('repo_sync.description_replaced',
                                      default: 'Description replaced by repository README via Repo Sync.'))
            issue.description = content
            issue.save!
          end
        else
          issue.init_journal(current_user,
                             I18n.t('repo_sync.description_set',
                                    default: 'Description populated from repository README via Repo Sync.'))
          issue.description = content
          issue.save!
        end
      end

      # Other root .md files → comments
      other_md_files(repo_dir).each do |file|
        name    = File.basename(file, '.md')
        content = safe_read(file)
        add_comment!(issue, repo_user, "**#{name}**\n\n#{content}")
      end
    end

    def process_subdirs!(repo_dir, parent_issue, current_user, repo_user)
      Dir.glob("#{repo_dir}/*/").each do |subdir|
        next unless File.directory?(subdir)
        name = File.basename(subdir)
        next if name.start_with?('.') || name == '.git'

        all_md = Dir.glob("#{subdir}**/*.md", File::FNM_CASEFOLD)
                     .select { |f| File.file?(f) }
                     .sort
        next if all_md.empty?

        readme      = all_md.find { |f| File.basename(f) =~ /\Areadme\.md\z/i }
        description = readme ? safe_read(readme) : ''
        other_md    = all_md.reject { |f| File.basename(f) =~ /\Areadme\.md\z/i }

        sub_issue = Issue.new(
          project:     parent_issue.project,
          tracker:     parent_issue.tracker,
          subject:     name.truncate(255),
          description: description,
          author:      current_user,
          status:      parent_issue.status,
          priority:    parent_issue.priority
        )
        sub_issue.parent_id = parent_issue.id
        sub_issue.save!

        other_md.each do |file|
          rel     = file.sub("#{subdir}", '')
          content = safe_read(file)
          add_comment!(sub_issue, repo_user, "**#{File.basename(file, '.md')}** (`#{rel}`)\n\n#{content}")
        end
      end
    end

    # ── Helpers ───────────────────────────────────────────────────────────────

    def find_readme(dir)
      Dir.glob("#{dir}/README.md", File::FNM_CASEFOLD)
         .select { |f| File.file?(f) }
         .first
    end

    def other_md_files(dir)
      Dir.glob("#{dir}/*.md", File::FNM_CASEFOLD)
         .select { |f| File.file?(f) }
         .reject { |f| File.basename(f) =~ /\Areadme\.md\z/i }
         .sort
    end

    def safe_read(path)
      size = File.size(path) rescue 0
      return "[File too large to import (>#{MAX_FILE_SIZE / 1024}KB)]" if size > MAX_FILE_SIZE

      raw = File.read(path, encoding: 'utf-8', invalid: :replace, undef: :replace)
      strip_supplementary(raw)
    rescue Errno::ENOENT, Errno::EACCES => e
      "[Error reading file: #{e.message}]"
    end

    # MySQL `utf8` columns only support the Basic Multilingual Plane (U+0000–U+FFFF).
    # Characters above U+FFFF (emoji, supplementary symbols) are 4-byte sequences that
    # MySQL rejects with "Incorrect string value". Replace them with [U+XXXXX] so the
    # text stays readable without requiring a db charset change to utf8mb4.
    def strip_supplementary(str)
      str.gsub(/[\u{10000}-\u{10FFFF}]/) { |ch| "[U+#{ch.ord.to_s(16).upcase}]" }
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
