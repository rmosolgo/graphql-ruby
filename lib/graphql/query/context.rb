# frozen_string_literal: true
#--
# typed: true

module GraphQL
  class Query
    # Expose some query-specific info to field resolve functions.
    # It delegates `[]` to the hash that's passed to `GraphQL::Query#initialize`.
    class Context

      class ExecutionErrors
        def initialize(ctx)
          @context = ctx
        end

        def add(err_or_msg)
          err = case err_or_msg
          when String
            GraphQL::ExecutionError.new(err_or_msg)
          when GraphQL::ExecutionError
            err_or_msg
          else
            raise ArgumentError, "expected String or GraphQL::ExecutionError, not #{err_or_msg.class} (#{err_or_msg.inspect})"
          end
          # This will assign ast_node and path
          @context.add_error(err)
        end

        alias :>> :add
        alias :push :add
      end

      extend Forwardable
      include Schema::Member::HasDataloader

      # **Returns**
      #
      # - `Array<GraphQL::ExecutionError>` — errors returned during execution
      attr_reader :errors

      # **Returns**
      #
      # - `GraphQL::Query` — The query whose context this is
      attr_reader :query

      # **Returns**
      #
      # - `GraphQL::Schema`
      attr_reader :schema

      # Make a new context which delegates key lookup to `values`
      #
      # **Parameters**
      #
      # - `query` (`GraphQL::Query`) — the query who owns this context
      # - `values` (`Hash`) — A hash of arbitrary values which will be accessible at query-time
      #
      # :call-seq:
      #   initialize(GraphQL::Query query:, schema:, Hash values:)
      def initialize(query:, schema: query.schema, values:)
        @query = query
        @schema = schema
        @provided_values = values || {}
        # Namespaced storage, where user-provided values are in `nil` namespace:
        @storage = Hash.new { |h, k| h[k] = {} }
        @storage[nil] = @provided_values
        @errors = []
        @indexed_errors = nil
        @indexed_errors_size = 0
        @scoped_context = ScopedContext.new(self)
      end

      # Modify this hash to return extensions to client.
      #
      # **Returns**
      #
      # - `Hash` — A hash that will be added verbatim to the result hash, as `"extensions" => { ... }`
      #
      # :call-seq:
      #   response_extensions() -> Hash
      def response_extensions
        namespace(:__query_result_extensions__)
      end

      def dataloader
        @dataloader ||= self[:dataloader] || (query.multiplex ? query.multiplex.dataloader : schema.dataloader_class.new)
      end

      attr_writer :interpreter # :nodoc:

      attr_writer :value # :nodoc:

      attr_reader :scoped_context # :nodoc:

      def []=(key, value)
        @provided_values[key] = value
      end

      def_delegators :@query, :trace

      def types
        @types ||= @query.types
      end

      attr_writer :types

      RUNTIME_METADATA_KEYS = Set.new([:current_object, :current_arguments, :current_field, :current_path]).freeze
      # **Method:** `[]=(key, value)` — Reassign `key` to the hash passed to [Schema#execute](rdoc-ref:Schema#execute) as `context:`

      # Lookup `key` from the hash passed to [Schema.execute](rdoc-ref:GraphQL::Schema.execute) as `context:`
      def [](key)
        if @scoped_context.key?(key)
          @scoped_context[key]
        elsif @provided_values.key?(key)
          @provided_values[key]
        elsif RUNTIME_METADATA_KEYS.include?(key)
          if key == :current_path
            current_path
          else
            (current_runtime_state = Fiber[:__graphql_runtime_info]) &&
              (query_runtime_state = current_runtime_state[@query]) &&
              (query_runtime_state.public_send(key))
          end
        else
          # not found
          nil
        end
      end

      # Return this value to tell the runtime
      # to exclude this field from the response altogether
      def skip
        GraphQL::Execution::Skip.new
      end

      # Add error at query-level.
      #
      # **Parameters**
      #
      # - `error` (`GraphQL::ExecutionError`) — an execution error
      #
      # **Returns**
      #
      # - `void`
      #
      # :call-seq:
      #   add_error(GraphQL::ExecutionError error) -> void
      def add_error(error)
        if !error.is_a?(GraphQL::RuntimeError)
          raise TypeError, "expected error to be a GraphQL::RuntimeError, but was #{error.class}"
        end
        errors << error
        nil
      end

      # Whether this exact error object is in `errors`. Errors are also pushed there directly (see `Schema.type_error`),
      # so this indexes whatever was added since the last call instead of tracking `add_error`.
      def error_added?(error) # :nodoc:
        @indexed_errors ||= {}.compare_by_identity
        while @indexed_errors_size < @errors.size
          @indexed_errors[@errors[@indexed_errors_size]] = true
          @indexed_errors_size += 1
        end
        @indexed_errors.key?(error)
      end

      # **Parameters**
      #
      # - `value` (`Object`) — Any object to be inserted directly into the final response
      #
      # **Returns**
      #
      # - `GraphQL::Execution::Interpreter::RawValue` — Return this from the field
      #
      # :call-seq:
      #   raw_value(Object value) -> GraphQL::Execution::Interpreter::RawValue
      def raw_value(value)
        GraphQL::Execution::Interpreter::RawValue.new(value)
      end

      # **Examples**
      #
      # **Example: Print the GraphQL backtrace during field resolution**
      #
      # ```ruby
      # puts ctx.backtrace
      # ```
      #
      # **Returns**
      #
      # - `GraphQL::Backtrace` — The backtrace for this point in query execution
      #
      # :call-seq:
      #   backtrace() -> GraphQL::Backtrace
      def backtrace
        GraphQL::Backtrace.new(self)
      end

      def execution_errors
        @execution_errors ||= ExecutionErrors.new(self)
      end

      def current_path
        current_runtime_state = Fiber[:__graphql_runtime_info]
        query_runtime_state = current_runtime_state && current_runtime_state[@query]

        path = query_runtime_state &&
          (result = query_runtime_state.current_result) &&
          (result.path)
        if path && (rn = query_runtime_state.current_result_name)
          path = path.dup
          path.push(rn)
        end
        path
      end

      def delete(key)
        if @scoped_context.key?(key)
          @scoped_context.delete(key)
        else
          @provided_values.delete(key)
        end
      end

      UNSPECIFIED_FETCH_DEFAULT = Object.new

      def fetch(key, default = UNSPECIFIED_FETCH_DEFAULT)
        if RUNTIME_METADATA_KEYS.include?(key)
          (runtime = Fiber[:__graphql_runtime_info]) &&
            (query_runtime_state = runtime[@query]) &&
            (query_runtime_state.public_send(key))
        elsif @scoped_context.key?(key)
          scoped_context[key]
        elsif @provided_values.key?(key)
          @provided_values[key]
        elsif default != UNSPECIFIED_FETCH_DEFAULT
          default
        elsif block_given?
          yield(self, key)
        else
          raise KeyError.new(key: key)
        end
      end

      def dig(key, *other_keys)
        if RUNTIME_METADATA_KEYS.include?(key)
          (current_runtime_state = Fiber[:__graphql_runtime_info]) &&
            (query_runtime_state = current_runtime_state[@query]) &&
            (obj = query_runtime_state.public_send(key)) &&
            if other_keys.empty?
              obj
            else
              obj.dig(*other_keys)
            end
        elsif @scoped_context.key?(key)
          @scoped_context.dig(key, *other_keys)
        else
          @provided_values.dig(key, *other_keys)
        end
      end

      def to_h
        if (current_scoped_context = @scoped_context.merged_context)
          @provided_values.merge(current_scoped_context)
        else
          @provided_values
        end
      end

      alias :to_hash :to_h

      def key?(key)
        @scoped_context.key?(key) || @provided_values.key?(key)
      end

      # **Returns**
      #
      # - `GraphQL::Schema::Warden`
      #
      # :call-seq:
      #   warden() -> GraphQL::Schema::Warden
      def warden
        @warden ||= (@query && @query.warden)
      end

      attr_writer :warden # :nodoc:

      # Get an isolated hash for `ns`. Doesn't affect user-provided storage.
      #
      # **Parameters**
      #
      # - `ns` (`Object`) — a usage-specific namespace identifier
      #
      # **Returns**
      #
      # - `Hash` — namespaced storage
      #
      # :call-seq:
      #   namespace(Object ns) -> Hash
      def namespace(ns)
        if ns == :interpreter
          self
        else
          @storage[ns]
        end
      end

      # **Returns**
      #
      # - `Boolean` — true if this namespace was accessed before
      #
      # :call-seq:
      #   namespace?(ns) -> bool
      def namespace?(ns)
        @storage.key?(ns)
      end

      def logger
        @query && @query.logger
      end

      def inspect
        "#<#{self.class} ...>"
      end

      def scoped_merge!(hash)
        @scoped_context.merge!(hash)
      end

      def scoped_set!(key, value)
        scoped_merge!(key => value)
        nil
      end

      # Use this when you need to do a scoped set _inside_ a lazy-loaded (or batch-loaded)
      # block of code.
      #
      # **Examples**
      #
      # **Example: using scoped context inside a promise**
      #
      # ```ruby
      # scoped_ctx = context.scoped
      # SomeBatchLoader.load(...).then do |thing|
      #   # use a scoped_ctx which was created _before_ dataloading:
      #   scoped_ctx.set!(:thing, thing)
      # end
      # ```
      #
      # **Returns**
      #
      # - `Context::Scoped`
      #
      # :call-seq:
      #   scoped() -> Context::Scoped
      def scoped
        Scoped.new(@scoped_context, current_path)
      end

      class Scoped
        def initialize(scoped_context, path)
          @path = path
          @scoped_context = scoped_context
        end

        def merge!(hash)
          @scoped_context.merge!(hash, at: @path)
        end

        def set!(key, value)
          @scoped_context.merge!({ key => value }, at: @path)
          nil
        end
      end
    end
  end
end

require "graphql/query/context/scoped_context"
