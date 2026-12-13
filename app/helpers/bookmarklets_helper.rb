# frozen_string_literal: true

module BookmarkletsHelper
  SONGSTERR_SOURCE = Rails.root.join('lib/songsterr/bookmarklet.js')
  URL_PLACEHOLDER = '__TABBY_URL__'
  TERSER_OPTIONS = { compress: { passes: 2 }, mangle: { toplevel: true }, output: { comments: false } }.freeze

  # A javascript: URL of the Songsterr bookmarklet, which sends the song page it's clicked on to the app URL
  def songsterr_bookmarklet(app_url)
    script = BookmarkletsHelper.minify(SONGSTERR_SOURCE).sub(/(["'])#{URL_PLACEHOLDER}\1/) { app_url.to_json }
    # browsers percent-decode the URL, and some treat # as the start of its fragment
    "javascript:#{script.gsub(/[%#]/) { format('%%%02X', it.ord) }}"
  end

  # The minified call of a bookmarklet's source, an ES module whose default export is a function of the app URL (placeholder)
  def self.minify(path)
    source = path.read
    Rails.cache.fetch(['bookmarklet', Digest::SHA256.hexdigest(source)]) do
      Terser.compile("(#{source.sub('export default ', '')})(#{URL_PLACEHOLDER.to_json})", TERSER_OPTIONS)
    end
  end
end
