# frozen_string_literal: true
require "spec_helper"

describe GraphQL::Pagination::Connection do
  it "uses custom item cursors through the public position hook" do
    connection_class = Class.new(GraphQL::Pagination::Connection) do
      def nodes
        items
      end

      def cursor_for(item)
        "cursor:#{item}"
      end
    end
    connection = connection_class.new([1, 2])

    assert_respond_to connection, :cursor_for_position
    assert_equal "cursor:2", connection.cursor_for_position(2, 1)
    assert_equal ["cursor:1", "cursor:2"], connection.edges.map(&:cursor)
    assert_equal "cursor:1", connection.start_cursor
    assert_equal "cursor:2", connection.end_cursor
    assert_equal "cursor:1", connection.range_add_edge(1).cursor
  end

  it "looks up the schema's cursor encoder once for all the cursors of a connection" do
    lookups = 0
    encoder = Module.new do
      def self.encode(text, nonce: false)
        "<#{text}>"
      end

      def self.decode(text, nonce: false)
        text[1..-2]
      end
    end
    schema = Class.new(GraphQL::Schema) do
      define_singleton_method(:cursor_encoder) do |new_encoder = nil|
        lookups += 1
        encoder
      end
    end
    context = GraphQL::Query.new(schema, "{ __typename }").context
    connection = GraphQL::Pagination::ArrayConnection.new([:a, :b, :c, :d], context: context, after: "<1>")

    assert_equal ["<2>", "<3>", "<4>"], connection.edges.map(&:cursor)
    assert_equal ["<2>", "<4>"], [connection.start_cursor, connection.end_cursor]
    assert_equal 1, lookups

    # Another context may belong to another schema, so the encoder is looked up again:
    connection.context = GraphQL::Query.new(schema, "{ __typename }").context
    assert_equal "<3>", connection.cursor_for(:c)
    assert_equal 2, lookups
  end

  it "assigns page positions through the custom edge accessor" do
    edge_class = Class.new(GraphQL::Pagination::Connection::Edge) do
      attr_reader :assigned_position

      def graphql_connection_position=(position)
        @assigned_position = position
        super
      end
    end
    context = GraphQL::Query.new(GraphQL::Schema, "{ __typename }").context
    connection = GraphQL::Pagination::ArrayConnection.new([1, 1], context: context, edge_class: edge_class)

    assert_equal [0, 1], connection.edges.map(&:assigned_position)
    assert_equal [0, 1], connection.edges.map(&:graphql_connection_position)
    assert_equal ["1", "2"], connection.edges.map { |edge| context.schema.cursor_encoder.decode(edge.cursor, nonce: true) }
    assert_equal connection.cursor_for(1), connection.range_add_edge(1).cursor
  end

  describe "was_authorized_by_scope_ites?" do
    it "doesn't raise an error for missing runtime state and it updates it if context is assigned later" do
      context = GraphQL::Query.new(GraphQL::Schema, "{ __typename }").context
      conn = GraphQL::Pagination::Connection.new([], context: context)
      assert_nil conn.was_authorized_by_scope_items?

      conn.context = context
      assert_nil conn.was_authorized_by_scope_items?

      Fiber[:__graphql_runtime_info] = { context.query => OpenStruct.new(was_authorized_by_scope_items: true) }
      conn.context = context
      assert_equal true, conn.was_authorized_by_scope_items?
    ensure
      Fiber[:__graphql_runtime_info] = nil
    end
  end
end

describe GraphQL::Pagination::RelationConnection do
  it "rejects malformed and oversized cursor offsets" do
    schema = Class.new(GraphQL::Schema) do
      cursor_encoder(ConnectionAssertions::NonceEnabledEncoder)
    end
    context = GraphQL::Query.new(schema, "{ __typename }").context
    connection = GraphQL::Pagination::RelationConnection.new([], context: context)

    ["-1", "0", "abc", "1e10", (2**63).to_s, (10**100).to_s].each do |cursor|
      encoded_cursor = ConnectionAssertions::NonceEnabledEncoder.encode(cursor)
      error = assert_raises(GraphQL::ExecutionError) do
        connection.send(:offset_from_cursor, encoded_cursor)
      end
      assert_includes error.message, "Invalid cursor"
    end
  end

  it "accepts a zero offset for after cursors only" do
    schema = Class.new(GraphQL::Schema) do
      cursor_encoder(ConnectionAssertions::NonceEnabledEncoder)
    end
    context = GraphQL::Query.new(schema, "{ __typename }").context
    connection_class = Class.new(GraphQL::Pagination::RelationConnection) do
      private

      def relation_offset(_relation)
        nil
      end
    end
    connection = connection_class.new([], context: context)
    encoded_cursor = ConnectionAssertions::NonceEnabledEncoder.encode("0")

    assert_equal 0, connection.send(:offset_from_cursor, encoded_cursor, allow_zero: true)
    assert_raises(GraphQL::ExecutionError) do
      connection.send(:offset_from_cursor, encoded_cursor)
    end
  end

  it "paginates duplicate nodes by position" do
    connection_class = Class.new(GraphQL::Pagination::RelationConnection) do
      private

      def relation_offset(_relation)
        nil
      end

      def relation_limit(_relation)
        nil
      end

      def relation_count(relation)
        relation.length
      end

      def null_relation(_relation)
        []
      end

      def set_offset(relation, offset)
        relation.drop(offset)
      end

      def set_limit(relation, limit)
        relation.first(limit)
      end
    end
    items = ["a", "a", "a", "b"]
    context = GraphQL::Query.new(GraphQL::Schema, "{ __typename }").context
    first_page = connection_class.new(items, first: 2, context: context, max_page_size: nil)
    second_page = connection_class.new(items, first: 2, after: first_page.end_cursor, context: context, max_page_size: nil)

    assert_equal ["a", "a"], first_page.nodes
    assert_equal ["a", "b"], second_page.nodes
    assert_respond_to first_page, :cursor_for_position
    assert_equal first_page.end_cursor, first_page.cursor_for_position(first_page.nodes.last, 1)
    assert_equal 2, first_page.edges.map(&:cursor).uniq.length
    error = assert_raises(GraphQL::ExecutionError) { first_page.cursor_for("missing") }
    assert_equal "Can't generate a cursor for an item outside this connection", error.message
  end

  it "uses overridden cursor_for for edges and page info cursors" do
    connection_class = Class.new(GraphQL::Pagination::ArrayConnection) do
      def cursor_for(item)
        "value:#{item}"
      end
    end
    relation_connection_class = Class.new(GraphQL::Pagination::RelationConnection) do
      def cursor_for(item)
        "value:#{item}"
      end

      private

      def relation_offset(_relation)
        nil
      end

      def relation_limit(_relation)
        nil
      end

      def relation_count(relation)
        relation.length
      end

      def null_relation(_relation)
        []
      end

      def set_offset(relation, offset)
        relation.drop(offset)
      end

      def set_limit(relation, limit)
        relation.first(limit)
      end
    end
    value_cursors = Module.new do
      def cursor_for(item)
        "value:#{item}"
      end
    end
    module_connection_class = Class.new(GraphQL::Pagination::ArrayConnection) do
      include value_cursors
    end
    context = GraphQL::Query.new(GraphQL::Schema, "{ __typename }").context

    [connection_class, relation_connection_class, module_connection_class].each do |conn_class|
      connection = conn_class.new(["a", "b", "c"], first: 2, context: context, max_page_size: nil)
      assert_equal ["value:a", "value:b"], connection.edges.map(&:cursor)
      assert_equal "value:a", connection.start_cursor
      assert_equal "value:b", connection.end_cursor
    end
  end

  it "loads nodes without context" do
    connection_class = Class.new(GraphQL::Pagination::RelationConnection) do
      private

      def limited_nodes
        items
      end
    end

    assert_equal [1, 2, 3], connection_class.new([1, 2, 3]).nodes
  end
end
