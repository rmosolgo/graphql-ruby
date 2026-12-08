# frozen_string_literal: true

require "json"
require "pathname"
require "tmpdir"
require_relative "../spec_helper"
require_relative "../../tool/docs/legacy"
require_relative "../../tool/docs/redirects"
require_relative "../../tool/docs/page_paths"

describe GraphQLDocs::LegacyAnchors do
  it "adds legacy method anchors beside RDoc method anchors" do
    Dir.mktmpdir("graphql-docs") do |directory|
      root = Pathname.new(directory)
      FileUtils.mkdir_p(root.join("js"))
      File.write(root.join("js/search_data.js"), <<~JS)
        var search_data = {"index":[
          {"name":"execute","full_name":"GraphQL::Schema::execute","type":"class_method","path":"GraphQL/Schema.html#method-c-execute"},
          {"name":"execute","full_name":"GraphQL::Schema#execute","type":"instance_method","path":"GraphQL/Schema.html#method-i-execute"}
        ]};
      JS
      FileUtils.mkdir_p(root.join("GraphQL"))
      File.write(root.join("GraphQL/Schema.html"), <<~HTML)
        <main>
        <div id="method-c-execute" class="method-detail anchor-link"></div>
        <div class="method-detail anchor-link" id="method-i-execute"></div>
        </main>
      HTML

      2.times { GraphQLDocs::LegacyAnchors.install(root: root) }

      generated = File.read(root.join("GraphQL/Schema.html"))
      _(generated).must_match(/<span id="execute-class_method" class="legacy-anchor"><\/span>\n<div id="method-c-execute"/)
      _(generated).must_match(/<span id="execute-instance_method" class="legacy-anchor"><\/span>\n<div class="method-detail anchor-link" id="method-i-execute"/)
      _(generated).wont_include('id="GraphQL::Schema::execute-class_method"')
      ["method-c-execute", "method-i-execute", "execute-class_method", "execute-instance_method"].each do |anchor|
        _(generated.scan(%(id="#{anchor}")).size).must_equal(1)
      end
    end
  end
end

describe GraphQLDocs::PagePaths do
  it "publishes guides at their pre-RDoc paths and other pages at RDoc's paths" do
    _(GraphQLDocs::PagePaths.page_url("guides/queries/executing_queries.md")).must_equal "queries/executing_queries.html"
    _(GraphQLDocs::PagePaths.page_url("guides/development/development.md")).must_equal "development/development.html"
    _(GraphQLDocs::PagePaths.page_url("docs/maintenance.md")).must_equal "docs/maintenance_md.html"
  end
end

describe GraphQLDocs::Redirects do
  def with_site(redirects_yaml)
    Dir.mktmpdir("graphql-docs") do |directory|
      root = Pathname.new(directory)
      output = root.join("site")
      FileUtils.mkdir_p(root.join("docs"))
      FileUtils.mkdir_p(root.join("guides/development"))
      File.write(root.join("guides/development/development.md"), "# Development\n")
      FileUtils.mkdir_p(output.join("js"))
      FileUtils.mkdir_p(output.join("development"))
      File.write(output.join("development/development.html"), "<p>Development guide</p>")
      File.write(output.join("js/search_data.js"), <<~JS)
        var search_data = {"index":[{"full_name":"GraphQL::Schema::execute","type":"class_method","path":"GraphQL/Schema.html#method-c-execute"}]};
      JS
      File.write(root.join("docs/redirects.yml"), redirects_yaml)
      yield(root, output)
    end
  end

  it "writes clean and html redirect entry points" do
    yaml = <<~YAML
      guide_source: guides
      redirects:
        - old_path: /development
          destination:
            kind: page
            value: guides/development/development.md
        - old_path: /queries/executing_queries_api
          destination:
            kind: rdoc_ref
            value: GraphQL::Schema.execute
    YAML
    with_site(yaml) do |root, output|
      GraphQLDocs::Redirects.generate(root: root, output: output)

      index = output.join("development/index.html")
      html = output.join("development.html")
      _(index).must_be :file?
      _(html).must_be :file?
      _(File.read(html)).must_include('window.location.replace("/development/development.html" + (window.location.hash || ""))')
      _(File.read(index)).must_include('href="development.html"')

      # The guide itself is untouched
      _(File.read(output.join("development/development.html"))).must_equal "<p>Development guide</p>"

      # RDoc-default guide URLs redirect to the guide
      legacy_rdoc = output.join("guides/development/development_md.html")
      _(legacy_rdoc).must_be :file?
      _(File.read(legacy_rdoc)).must_include('window.location.replace("/development/development.html"')

      api_redirect = File.read(output.join("queries/executing_queries_api/index.html"))
      _(api_redirect).must_include('window.location.replace("/GraphQL/Schema.html" + (window.location.hash || "#method-c-execute"))')
    end
  end

  it "refuses to overwrite a published page" do
    yaml = <<~YAML
      redirects:
        - old_path: /development/development
          destination:
            kind: rdoc_ref
            value: GraphQL::Schema.execute
    YAML
    with_site(yaml) do |root, output|
      err = _ { GraphQLDocs::Redirects.generate(root: root, output: output) }.must_raise ArgumentError
      _(err.message).must_include "would overwrite the published page development/development.html"
    end
  end
end
