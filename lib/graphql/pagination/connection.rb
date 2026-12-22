# frozen_string_literal: true
#--
# typed: true

module GraphQL
  module Pagination
    # A Connection wraps a list of items and provides cursor-based pagination over it.
    #
    # Connections were introduced by Facebook's `Relay` front-end framework, but
    # proved to be generally useful for GraphQL APIs. When in doubt, use connections
    # to serve lists (like Arrays, ActiveRecord::Relations) via GraphQL.
    #
    # Unlike the previous connection implementation, these default to bidirectional pagination.
    #
    # Pagination arguments and context may be provided at initialization or assigned later (see [Schema::Field::ConnectionExtension](rdoc-ref:Schema::Field::ConnectionExtension)).
    class Connection
      class PaginationImplementationMissingError < GraphQL::Error
      end

      class << self
        # Subclasses may override `cursor_for` to build their own cursors (for example, value-based cursors).
        # In that case, position-based cursors from the parent class would be wrong, so `cursor_for_position`
        # should call the overridden `cursor_for` instead.
        #
        # The result is cached on each class, since it's the same for every instance.
        def custom_cursor_for?(default_owner) # :nodoc:
          if !defined?(@custom_cursor_for)
            @custom_cursor_for = instance_method(:cursor_for).owner != default_owner
          end
          @custom_cursor_for
        end
      end

      # **Returns**
      #
      # - `Object` — A list object, from the application. This is the unpaginated value passed into the connection.
      attr_reader :items

      # **Returns**
      #
      # - `GraphQL::Query::Context`
      attr_reader :context

      def context=(new_ctx)
        @context = new_ctx
        @schema_cursor_encoder = nil
        if @was_authorized_by_scope_items.nil?
          @was_authorized_by_scope_items = detect_was_authorized_by_scope_items
        end
        @context
      end

      # **Returns**
      #
      # - `Object` — the object this collection belongs to
      attr_accessor :parent

      # Raw access to client-provided values. (`max_page_size` not applied to first or last.)
      attr_accessor :before_value, :after_value, :first_value, :last_value

      # **Returns**
      #
      # - `String, nil` — the client-provided cursor. `""` is treated as `nil`.
      #
      # :call-seq:
      #   before() -> String | nil
      def before
        if defined?(@before)
          @before
        else
          @before = @before_value == "" ? nil : @before_value
        end
      end

      # **Returns**
      #
      # - `String, nil` — the client-provided cursor. `""` is treated as `nil`.
      #
      # :call-seq:
      #   after() -> String | nil
      def after
        if defined?(@after)
          @after
        else
          @after = @after_value == "" ? nil : @after_value
        end
      end

      # **Returns**
      #
      # - `Hash<Symbol => Object>` — The field arguments from the field that returned this connection
      attr_accessor :arguments

      # **Parameters**
      #
      # - `items` (`Object`) — some unpaginated collection item, like an `Array` or `ActiveRecord::Relation`
      # - `context` (`Query::Context`)
      # - `parent` (`Object`) — The object this collection belongs to
      # - `first` (`Integer, nil`) — The limit parameter from the client, if it provided one
      # - `after` (`String, nil`) — A cursor for pagination, if the client provided one
      # - `last` (`Integer, nil`) — Limit parameter from the client, if provided
      # - `before` (`String, nil`) — A cursor for pagination, if the client provided one.
      # - `arguments` (`Hash`) — The arguments to the field that returned the collection wrapped by this connection
      # - `max_page_size` (`Integer, nil`) — A configured value to cap the result size. Applied as `first` if neither first or last are given and no `default_page_size` is set.
      # - `default_page_size` (`Integer, nil`) — A configured value to determine the result size when neither first or last are given.
      #
      # :call-seq:
      #   initialize(Object items, Object parent:, field:, Query::Context context:, Integer | nil first:, String | nil after:, Integer | nil max_page_size:, Integer | nil default_page_size:, Integer | nil last:, String | nil before:, edge_class:, Hash arguments:)
      def initialize(items, parent: nil, field: nil, context: nil, first: nil, after: nil, max_page_size: NOT_CONFIGURED, default_page_size: NOT_CONFIGURED, last: nil, before: nil, edge_class: nil, arguments: nil)
        @items = items
        @parent = parent
        @context = context
        @field = field
        @first_value = first
        @after_value = after
        @last_value = last
        @before_value = before
        @arguments = arguments
        @edge_class = edge_class || self.class.const_get(:Edge)
        # This is only true if the object was _initialized_ with an override
        # or if one is assigned later.
        @has_max_page_size_override = max_page_size != NOT_CONFIGURED
        @max_page_size = if max_page_size == NOT_CONFIGURED
          nil
        else
          max_page_size
        end
        @has_default_page_size_override = default_page_size != NOT_CONFIGURED
        @default_page_size = if default_page_size == NOT_CONFIGURED
          nil
        else
          default_page_size
        end
        @was_authorized_by_scope_items = detect_was_authorized_by_scope_items
      end

      attr_writer :was_authorized_by_scope_items

      def was_authorized_by_scope_items?
        @was_authorized_by_scope_items
      end

      def max_page_size=(new_value)
        @has_max_page_size_override = true
        @max_page_size = new_value
      end

      def max_page_size
        if @has_max_page_size_override
          @max_page_size
        else
          context.schema.default_max_page_size
        end
      end

      def has_max_page_size_override?
        @has_max_page_size_override
      end

      def default_page_size=(new_value)
        @has_default_page_size_override = true
        @default_page_size = new_value
      end

      def default_page_size
        if @has_default_page_size_override
          @default_page_size
        else
          context.schema.default_page_size
        end
      end

      def has_default_page_size_override?
        @has_default_page_size_override
      end

      attr_writer :first
      # **Returns**
      #
      # - `Integer, nil` — A clamped `first` value. (The underlying instance variable doesn't have limits on it.) If neither `first` nor `last` is given, but `default_page_size` is present, default_page_size is used for first. If `default_page_size` is greater than `max_page_size``, it'll be clamped down to `max_page_size`. If `default_page_size` is nil, use `max_page_size`.
      #
      # :call-seq:
      #   first() -> Integer | nil
      def first
        @first ||= begin
          capped = limit_pagination_argument(@first_value, max_page_size)
          if capped.nil? && last.nil?
            capped = limit_pagination_argument(default_page_size, max_page_size) || max_page_size
          end
          capped
        end
      end

      # This is called by `Relay::RangeAdd` -- it can be overridden
      # when `item` needs some modifications based on this connection's state.
      #
      # **Parameters**
      #
      # - `item` (`Object`) — An item newly added to `items`
      #
      # **Returns**
      #
      # - `Edge`
      #
      # :call-seq:
      #   range_add_edge(Object item) -> Edge
      def range_add_edge(item)
        edge_class.new(item, self)
      end

      attr_writer :last
      # **Returns**
      #
      # - `Integer, nil` — A clamped `last` value. (The underlying instance variable doesn't have limits on it)
      #
      # :call-seq:
      #   last() -> Integer | nil
      def last
        @last ||= limit_pagination_argument(@last_value, max_page_size)
      end

      # **Returns**
      #
      # - `Array<Edge>` — [nodes](rdoc-ref:nodes), but wrapped with Edge instances
      #
      # :call-seq:
      #   edges() -> Array[Edge]
      def edges
        @edges ||= nodes.each_with_index.map do |n, index|
          edge = @edge_class.new(n, self)
          edge.graphql_connection_position = index
          edge
        end
      end

      # **Returns**
      #
      # - `Class` — A wrapper class for edges of this connection
      attr_accessor :edge_class

      # **Returns**
      #
      # - `GraphQL::Schema::Field` — The field this connection was returned by
      attr_accessor :field
  
      # **Returns**
      # 
      # - `GraphQL::Execution::Lookahead` Selections on this connection, set by connection fields
      attr_accessor :lookahead

      # **Returns**
      #
      # - `Array<Object>` — A slice of [items](rdoc-ref:items), constrained by `@first_value`/`@after_value`/`@last_value`/`@before_value`
      #
      # :call-seq:
      #   nodes() -> Array[Object]
      def nodes
        raise PaginationImplementationMissingError, "Implement #{self.class}#nodes to paginate `@items`"
      end

      # A dynamic alias for compatibility with [GraphQL::Types::Relay::BaseConnection](rdoc-ref:GraphQL::Types::Relay::BaseConnection).
      # **Deprecated:** use [nodes](rdoc-ref:#nodes) instead
      def edge_nodes
        nodes
      end

      # The connection object itself implements `PageInfo` fields
      def page_info
        self
      end

      # **Returns**
      #
      # - `Boolean` — True if there are more items after this page
      #
      # :call-seq:
      #   has_next_page() -> bool
      def has_next_page
        raise PaginationImplementationMissingError, "Implement #{self.class}#has_next_page to return the next-page check"
      end

      # **Returns**
      #
      # - `Boolean` — True if there were items before these items
      #
      # :call-seq:
      #   has_previous_page() -> bool
      def has_previous_page
        raise PaginationImplementationMissingError, "Implement #{self.class}#has_previous_page to return the previous-page check"
      end

      # **Returns**
      #
      # - `String` — The cursor of the first item in [nodes](rdoc-ref:nodes)
      #
      # :call-seq:
      #   start_cursor() -> String
      def start_cursor
        nodes.first && cursor_for_position(nodes.first, 0)
      end

      # **Returns**
      #
      # - `String` — The cursor of the last item in [nodes](rdoc-ref:nodes)
      #
      # :call-seq:
      #   end_cursor() -> String
      def end_cursor
        nodes.last && cursor_for_position(nodes.last, nodes.length - 1)
      end

      # Return a cursor for this item.
      #
      # **Parameters**
      #
      # - `item` (`Object`) — one of the passed in [items](rdoc-ref:items), taken from [nodes](rdoc-ref:nodes)
      #
      # **Returns**
      #
      # - `String`
      #
      # :call-seq:
      #   cursor_for(Object item) -> String
      def cursor_for(item)
        raise PaginationImplementationMissingError, "Implement #{self.class}#cursor_for(item) to return the cursor for #{item.inspect}"
      end

      def cursor_for_position(item, _position) # :nodoc:
        cursor_for(item)
      end

      private

      def cursor_index_for(item, collection)
        @cursor_indexes ||= {}.compare_by_identity.tap do |indexes|
          collection.each_with_index { |node, index| indexes[node] ||= index }
        end
        @cursor_indexes.fetch(item) do
          raise GraphQL::ExecutionError, "Can't generate a cursor for an item outside this connection"
        end
      end

      def detect_was_authorized_by_scope_items
        if @context &&
            (current_runtime_state = Fiber[:__graphql_runtime_info]) &&
            (query_runtime_state = current_runtime_state[@context.query])
          query_runtime_state.was_authorized_by_scope_items
        else
          nil
        end
      end

      # **Parameters**
      #
      # - `argument` (`nil, Integer`) — `first` or `last`, as provided by the client
      # - `max_page_size` (`nil, Integer`)
      #
      # **Returns**
      #
      # - `nil, Integer` — `nil` if the input was `nil`, otherwise a value between `0` and `max_page_size`
      #
      # :call-seq:
      #   limit_pagination_argument(nil | Integer argument, nil | Integer max_page_size) -> nil | Integer
      def limit_pagination_argument(argument, max_page_size)
        if argument
          if argument < 0
            argument = 0
          elsif max_page_size && argument > max_page_size
            argument = max_page_size
          end
        end
        argument
      end

      def decode(cursor)
        schema_cursor_encoder.decode(cursor, nonce: true)
      end

      def encode(cursor)
        schema_cursor_encoder.encode(cursor, nonce: true)
      end

      # `Schema.cursor_encoder` searches the schema's superclasses,
      # so look it up once for this connection instead of once for each cursor.
      def schema_cursor_encoder
        @schema_cursor_encoder ||= context.schema.cursor_encoder
      end

      # A wrapper around paginated items. It includes a [cursor](rdoc-ref:#cursor) for pagination
      # and could be extended with custom relationship-level data.
      class Edge
        attr_reader :node

        # The zero-based position of this edge in the page
        attr_accessor :graphql_connection_position # :nodoc:

        def initialize(node, connection)
          @connection = connection
          @node = node
        end

        def parent
          @connection.parent
        end

        def cursor
          @cursor ||= if @graphql_connection_position
            @connection.cursor_for_position(@node, @graphql_connection_position)
          else
            @connection.cursor_for(@node)
          end
        end

        def was_authorized_by_scope_items?
          @connection.was_authorized_by_scope_items?
        end
      end
    end
  end
end
