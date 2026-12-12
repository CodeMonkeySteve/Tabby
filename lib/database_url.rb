# frozen_string_literal: true

module DatabaseUrl
  def self.from_env(env = ENV)
    url = env['POSTGRESQL_URL'].presence || Kreds.fetch!(:postgresql, :url)
    host = env['POSTGRESQL_HOST'].presence
    host ? with_host(url, host) : url
  end

  def self.with_host(url, host)
    uri = URI(url)
    userinfo = uri.userinfo
    uri.host = host
    # URI clears the credentials when the host changes, so they don't leak to another host
    uri.userinfo = userinfo
    uri.to_s
  end
  private_class_method :with_host
end
