require 'uri'

module RedmineRepoSync
  class RepoSync < ActiveRecord::Base
    self.table_name = 'repo_syncs'

    # Override model_name so form helpers use repo_sync[...] params, not the
    # namespaced redmine_repo_sync_repo_sync[...] which the controller can't
    # easily parse with params.require(:repo_sync).
    def self.model_name
      ActiveModel::Name.new(self, nil, 'RepoSync')
    end

    belongs_to :issue
    belongs_to :project

    VALID_AUTH_TYPES = %w[none https ssh].freeze
    VALID_STATUSES   = %w[pending syncing synced error].freeze

    validates :url,       presence: true
    validates :issue_id,  presence: true
    validates :project_id, presence: true
    validates :auth_type, inclusion: { in: VALID_AUTH_TYPES }
    validates :status,    inclusion: { in: VALID_STATUSES }

    before_validation :extract_repo_name_from_url

    # ── Encrypted credential storage ─────────────────────────────────────────

    def auth_secret=(value)
      return if value.blank?
      self[:auth_secret] = self.class.encryptor.encrypt_and_sign(value.to_s)
    end

    def auth_secret
      raw = self[:auth_secret]
      return nil if raw.blank?
      self.class.encryptor.decrypt_and_verify(raw)
    rescue ActiveSupport::MessageEncryptor::InvalidMessage,
           ActiveSupport::MessageVerifier::InvalidSignature
      nil
    end

    # ── Sync ──────────────────────────────────────────────────────────────────

    def perform_sync!(current_user, description_action: 'replace')
      update!(status: 'syncing', error_message: nil)

      RedmineRepoSync::GitService.new(self).sync!(current_user, description_action: description_action)

      update!(status: 'synced', last_synced_at: Time.current)
    rescue => e
      update!(status: 'error', error_message: e.message.to_s.truncate(500))
      raise
    end

    # ── User lookup ───────────────────────────────────────────────────────────

    # Tries to find an existing Redmine user matching the repo name (active or
    # deactivated). Does NOT create users. Returns nil if none found.
    def find_repo_user
      name = repo_name.to_s.strip
      return nil if name.blank?

      User.where(login: name).first ||
        User.where(firstname: name).first ||
        User.where(lastname: name).first
    end

    # ── Class helpers ─────────────────────────────────────────────────────────

    def self.encryptor
      key = ActiveSupport::KeyGenerator.new(
        Rails.application.secret_key_base.to_s,
        iterations:        1000,
        hash_digest_class: OpenSSL::Digest::SHA256
      ).generate_key('redmine_repo_sync_v1', 32)
      ActiveSupport::MessageEncryptor.new(key)
    end

    private

    def extract_repo_name_from_url
      return if url.blank?
      self.repo_name = parse_repo_name_from(url)
    end

    def parse_repo_name_from(raw_url)
      uri_str = raw_url.to_s.strip
      # SSH form: git@github.com:user/repo.git  or  user@host:path/repo.git
      if uri_str.match(/\A[\w][\w.-]*@[^:]+:(.+)\z/)
        path = Regexp.last_match(1)
        File.basename(path.to_s, '.git')
      else
        begin
          File.basename(URI.parse(uri_str).path.to_s, '.git')
        rescue URI::InvalidURIError
          uri_str.split('/').last.to_s.gsub(/\.git\z/, '').presence || 'repo'
        end
      end
    end
  end
end
