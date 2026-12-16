# frozen_string_literal: true
#--
# typed: true
module GraphQL
  module Analysis
    # Depth first traversal through a query AST, calling AST analyzers
    # along the way.
    #
    # The visitor is a special case of GraphQL::Language::StaticVisitor, visiting
    # only the selected operation, providing helpers for common use cases such
    # as skipped fields and visiting fragment spreads.
    #
    # See [GraphQL::Analysis::Analyzer](rdoc-ref:GraphQL::Analysis::Analyzer) AST Analyzers for queries
    class Visitor < GraphQL::Language::StaticVisitor
      def initialize(query:, analyzers:, timeout:)
        @analyzers = analyzers
        @path = []
        @object_types = []
        @directives = []
        @field_definitions = []
        @argument_definitions = []
        @directive_definitions = []
        @rescued_errors = []
        @query = query
        @schema = query.schema
        @types = query.types
        @response_path = []
        @skip_stack = [false]
        # For each selection set being visited, the fragments already inlined into it.
        @inlined_fragments_stack = [{}]
        @timeout_time = if timeout
          Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_second) + timeout
        else
          Float::INFINITY
        end
        super(query.selected_operation)
      end

      # **Returns**
      #
      # - `GraphQL::Query` — the query being visited
      attr_reader :query

      # **Returns**
      #
      # - `Array<GraphQL::ObjectType>` — Types whose scope we've entered
      attr_reader :object_types

      # **Returns**
      #
      # - `Array<GraphQL::AnalysisError>` — Array of errors rescued during analysis
      attr_reader :rescued_errors

      def visit
        return unless @document
        super
      end

      # Visit Helpers

      # See [GraphQL::Query#arguments_for](rdoc-ref:GraphQL::Query#arguments_for)
      #
      # **Returns**
      #
      # - `GraphQL::Execution::Interpreter::Arguments` — Arguments for this node, merging default values, literal values and query variables
      #
      # :call-seq:
      #   arguments_for(ast_node, field_definition) -> GraphQL::Execution::Interpreter::Arguments
      def arguments_for(ast_node, field_definition)
        @query.arguments_for(ast_node, field_definition)
      end

      # **Returns**
      #
      # - `Boolean` — If the visitor is currently inside a fragment definition
      #
      # :call-seq:
      #   visiting_fragment_definition?() -> bool
      def visiting_fragment_definition?
        @in_fragment_def
      end

      # **Returns**
      #
      # - `Boolean` — If the current node should be skipped because of a skip or include directive
      #
      # :call-seq:
      #   skipping?() -> bool
      def skipping?
        @skipping
      end

      # **Returns**
      #
      # - `Array<String>` — The path to the response key for the current field
      #
      # :call-seq:
      #   response_path() -> Array[String]
      def response_path
        @response_path.dup
      end

      # rubocop:disable Development/NoEvalCop This eval takes static inputs at load-time
      # Visitor Hooks
      [
        :operation_definition, :fragment_definition,
        :inline_fragment, :field, :directive, :argument
      ].each do |node_type|
        module_eval <<-RUBY, __FILE__, __LINE__
        def call_on_enter_#{node_type}(node, parent)
          @analyzers.each do |a|
            a.on_enter_#{node_type}(node, parent, self)
          rescue AnalysisError => err
            @rescued_errors << err
          end
        end

        def call_on_leave_#{node_type}(node, parent)
          @analyzers.each do |a|
            a.on_leave_#{node_type}(node, parent, self)
          rescue AnalysisError => err
            @rescued_errors << err
          end
        end

        RUBY
      end
      # rubocop:enable Development/NoEvalCop

      def call_on_enter_fragment_spread(node, parent)
        @analyzers.select do |analyzer|
          !analyzer.on_enter_fragment_spread(node, parent, self).equal?(Analyzer::SKIP_FRAGMENT_SPREAD_CHILDREN)
        rescue AnalysisError => err
          @rescued_errors << err
          true
        end
      end

      def call_on_leave_fragment_spread(node, parent)
        @analyzers.each do |analyzer|
          analyzer.on_leave_fragment_spread(node, parent, self)
        rescue AnalysisError => err
          @rescued_errors << err
        end
      end

      def on_operation_definition(node, parent)
        check_timeout
        object_type = @schema.root_type_for_operation(node.operation_type)
        @object_types.push(object_type)
        @path.push("#{node.operation_type}#{node.name ? " #{node.name}" : ""}")
        @inlined_fragments_stack.push({})
        call_on_enter_operation_definition(node, parent)
        super
        call_on_leave_operation_definition(node, parent)
        @inlined_fragments_stack.pop
        @object_types.pop
        @path.pop
      end

      def on_inline_fragment(node, parent)
        check_timeout
        object_type = if node.type
          @types.type(node.type.name)
        else
          @object_types.last
        end
        @object_types.push(object_type)
        @path.push("...#{node.type ? " on #{node.type.name}" : ""}")
        @skipping = @skip_stack.last || skip?(node)
        @skip_stack << @skipping
        call_on_enter_inline_fragment(node, parent)
        super
        @skipping = @skip_stack.pop
        call_on_leave_inline_fragment(node, parent)
        @object_types.pop
        @path.pop
      end

      def on_field(node, parent)
        check_timeout
        @response_path.push(node.alias || node.name)
        parent_type = @object_types.last
        # This could be nil if the previous field wasn't found:
        field_definition = parent_type && @types.field(parent_type, node.name)
        @field_definitions.push(field_definition)
        if !field_definition.nil?
          next_object_type = field_definition.type.unwrap
          @object_types.push(next_object_type)
        else
          @object_types.push(nil)
        end
        @path.push(node.alias || node.name)

        @skipping = @skip_stack.last || skip?(node)
        @skip_stack << @skipping

        @inlined_fragments_stack.push({})
        call_on_enter_field(node, parent)
        super
        @skipping = @skip_stack.pop
        call_on_leave_field(node, parent)
        @inlined_fragments_stack.pop
        @response_path.pop
        @field_definitions.pop
        @object_types.pop
        @path.pop
      end

      def on_directive(node, parent)
        check_timeout
        directive_defn = @schema.directives[node.name]
        @directive_definitions.push(directive_defn)
        call_on_enter_directive(node, parent)
        super
        call_on_leave_directive(node, parent)
        @directive_definitions.pop
      end

      def on_argument(node, parent)
        check_timeout
        argument_defn = if (arg = @argument_definitions.last)
          arg_type = arg.type.unwrap
          if arg_type.kind.input_object?
            @types.argument(arg_type, node.name)
          else
            nil
          end
        elsif (directive_defn = @directive_definitions.last)
          @types.argument(directive_defn, node.name)
        elsif (field_defn = @field_definitions.last)
          @types.argument(field_defn, node.name)
        else
          nil
        end

        @argument_definitions.push(argument_defn)
        @path.push(node.name)
        call_on_enter_argument(node, parent)
        super
        call_on_leave_argument(node, parent)
        @argument_definitions.pop
        @path.pop
      end

      def on_fragment_spread(node, parent)
        check_timeout
        @path.push("... #{node.name}")
        @skipping = @skip_stack.last || skip?(node)
        @skip_stack << @skipping

        child_analyzers = call_on_enter_fragment_spread(node, parent)
        # Spreading the same fragment again into this selection set adds no new selections, so don't visit it again.
        inlined_fragments = @inlined_fragments_stack.last
        inlined_key = [node.name, @object_types.last, @skipping]
        if (inline_fragment = !inlined_fragments.key?(inlined_key))
          inlined_fragments[inlined_key] = true
          all_analyzers = @analyzers
          @analyzers = child_analyzers
          begin
            enter_fragment_spread_inline(node)
          ensure
            @analyzers = all_analyzers
          end
        end
        super
        @skipping = @skip_stack.pop
        leave_fragment_spread_inline(node) if inline_fragment
        call_on_leave_fragment_spread(node, parent)
        @path.pop
      end

      # **Returns**
      #
      # - `GraphQL::BaseType` — The current object type
      #
      # :call-seq:
      #   type_definition() -> GraphQL::BaseType
      def type_definition
        @object_types.last
      end

      # **Returns**
      #
      # - `GraphQL::BaseType` — The type which the current type came from
      #
      # :call-seq:
      #   parent_type_definition() -> GraphQL::BaseType
      def parent_type_definition
        @object_types[-2]
      end

      # **Returns**
      #
      # - `GraphQL::Field, nil` — The most-recently-entered GraphQL::Field, if currently inside one
      #
      # :call-seq:
      #   field_definition() -> GraphQL::Field | nil
      def field_definition
        @field_definitions.last
      end

      # **Returns**
      #
      # - `GraphQL::Field, nil` — The GraphQL field which returned the object that the current field belongs to
      #
      # :call-seq:
      #   previous_field_definition() -> GraphQL::Field | nil
      def previous_field_definition
        @field_definitions[-2]
      end

      # **Returns**
      #
      # - `GraphQL::Directive, nil` — The most-recently-entered GraphQL::Directive, if currently inside one
      #
      # :call-seq:
      #   directive_definition() -> GraphQL::Directive | nil
      def directive_definition
        @directive_definitions.last
      end

      # **Returns**
      #
      # - `GraphQL::Argument, nil` — The most-recently-entered GraphQL::Argument, if currently inside one
      #
      # :call-seq:
      #   argument_definition() -> GraphQL::Argument | nil
      def argument_definition
        @argument_definitions.last
      end

      # **Returns**
      #
      # - `GraphQL::Argument, nil` — The previous GraphQL argument
      #
      # :call-seq:
      #   previous_argument_definition() -> GraphQL::Argument | nil
      def previous_argument_definition
        @argument_definitions[-2]
      end

      private

      # Visit a fragment spread inline instead of visiting the definition
      # by itself.
      def enter_fragment_spread_inline(fragment_spread)
        fragment_def = query.fragments[fragment_spread.name]

        object_type = if fragment_def.type
          @types.type(fragment_def.type.name)
        else
          object_types.last
        end

        object_types << object_type

        on_fragment_definition_children(fragment_def) unless @analyzers.empty?
      end

      # Visit a fragment spread inline instead of visiting the definition
      # by itself.
      def leave_fragment_spread_inline(_fragment_spread)
        object_types.pop
      end

      def skip?(ast_node)
        dir = ast_node.directives
        !dir.empty? && !GraphQL::Execution::DirectiveChecks.include?(dir, query)
      end

      def check_timeout
        if Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_second) > @timeout_time
          raise GraphQL::Analysis::TimeoutError
        end
      end
    end
  end
end
