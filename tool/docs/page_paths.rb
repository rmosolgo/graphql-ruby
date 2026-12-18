# frozen_string_literal: true

module GraphQLDocs
  # Guides were published by Jekyll at `/<directory>/<page>.html`, and GitHub
  # Pages also serves those at the extensionless `/<directory>/<page>`. Publish
  # guide pages at the same paths so existing links keep working, instead of
  # RDoc's default `guides/<directory>/<page>_md.html`.
  module PagePaths
    GUIDE_SOURCE = %r{\Aguides/(.+)\.md\z}.freeze

    module_function

    # @param source [String] a source file path relative to the repository root
    # @return [String, nil] the published path for a guide, or nil if `source` is not a guide
    def guide_url(source)
      legacy = source[GUIDE_SOURCE, 1]
      legacy && "#{legacy}.html"
    end

    # @param source [String] a text file path relative to the repository root
    # @return [String] the path RDoc publishes it at
    def page_url(source)
      guide_url(source) || "#{source.tr(".", "_")}.html"
    end
  end
end
