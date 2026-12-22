# frozen_string_literal: true
require "spec_helper"
require_relative "../subscriptions_spec"
describe GraphQL::Execution::Interpreter do
  module InterpreterTest
    class Box
      def initialize(value: nil, &block)
        @value = value
        @block = block
      end

      def value
        if @block
          @value = @block.call
          @block = nil
        end
        @value
      end
    end

    class BaseField < GraphQL::Schema::Field
    end

    class BaseObject < GraphQL::Schema::Object
      field_class(BaseField)
    end

    module BaseInterface
      include GraphQL::Schema::Interface
      field_class(BaseField)
    end

    class Expansion < BaseObject
      field :sym, String, null: false
      field :lazy_sym, String, null: false, resolve_legacy_instance_method: true
      field :name, String, null: false
      field :cards, ["InterpreterTest::Card"], null: false, resolve_legacy_instance_method: true

      def self.authorized?(expansion, ctx)
        if expansion.sym == "NOPE"
          false
        else
          true
        end
      end

      def cards
        Query::CARDS.select { |c| c.expansion_sym == @object.sym }
      end

      def lazy_sym
        Box.new(value: object.sym)
      end

      field :always_cached_value, Integer, null: false, resolve_legacy_instance_method: true
      def always_cached_value
        raise "should never be called"
      end
    end

    class Card < BaseObject
      field :name, String, null: false
      field :colors, "[InterpreterTest::Color]", null: false
      field :expansion, Expansion, null: false, resolve_legacy_instance_method: true

      def expansion
        Query::EXPANSIONS.find { |e| e.sym == @object.expansion_sym }
      end

      field :parent_class_name, String, null: false, extras: [:parent], resolve_legacy_instance_method: true

      def parent_class_name(parent:)
        parent.class.name
      end
    end

    class Color < GraphQL::Schema::Enum
      value "WHITE"
      value "BLUE"
      value "BLACK"
      value "RED"
      value "GREEN"
    end

    class Entity < GraphQL::Schema::Union
      possible_types Card, Expansion

      def self.resolve_type(obj, ctx)
        obj.sym ? Expansion : Card
      end
    end

    class FieldCounter < BaseObject
      implements GraphQL::Types::Relay::Node

      field :field_counter, FieldCounter, null: false, resolve_legacy_instance_method: true
      def field_counter; self.class.generate_tag(context); end

      field :calls, Integer, null: false, resolve_legacy_instance_method: true do
        argument :expected, Integer
      end

      def calls(expected:)
        c = context[:calls] += 1
        if c != expected
          raise "Expected #{expected} calls but had #{c} so far"
        else
          c
        end
      end

      field :runtime_info, String, null: false do
        argument :a, Integer, required: false
        argument :b, Integer, required: false
      end

      def runtime_info(a: nil, b: nil)
        inspect_context
      end

      field :lazy_runtime_info, String, null: false do
        argument :a, Integer, required: false
        argument :b, Integer, required: false
      end

      def lazy_runtime_info(a: nil, b: nil)
        Box.new { inspect_context }
      end

      def self.generate_tag(context)
        context[:field_counters_count] ||= 0
        current_count = context[:field_counters_count] += 1
        "field_counter_#{current_count}"
      end

      private

      def inspect_context
        "<#{interpreter_context_for(:current_object).object.inspect}> #{interpreter_context_for(:current_path)} -> #{interpreter_context_for(:current_field).path}(#{interpreter_context_for(:current_arguments).size})"
      end

      def interpreter_context_for(key)
        # Make sure it's set in query context and interpreter namespace.
        base_ctx_value = context[key]
        interpreter_ctx_value = context.namespace(:interpreter)[key]
        if base_ctx_value != interpreter_ctx_value
          raise "Context mismatch for #{key} -> #{base_ctx_value} / interpreter: #{interpreter_ctx_value}"
        else
          base_ctx_value
        end
      end
    end

    class Query < BaseObject
      # Try a root-level authorized hook that returns a lazy value
      def self.authorized?(obj, ctx)
        Box.new(value: true)
      end

      field :card, Card, resolve_legacy_instance_method: true do
        argument :name, String
      end

      def card(name:)
        Box.new(value: CARDS.find { |c| c.name == name })
      end

      field :expansion, Expansion, resolve_legacy_instance_method: true do
        argument :sym, String
      end

      def expansion(sym:)
        EXPANSIONS.find { |e| e.sym == sym }
      end

      field :expansion_raw, Expansion, null: false, resolve_legacy_instance_method: true

      def expansion_raw
        raw_value(sym: "RAW", name: "Raw expansion", always_cached_value: 42)
      end

      field :expansion_mixed, [Expansion], null: false, resolve_legacy_instance_method: true

      def expansion_mixed
        expansions + [expansion_raw]
      end

      field :expansions, [Expansion], null: false, resolve_legacy_instance_method: true
      def expansions
        EXPANSIONS
      end

      class ExpansionData < OpenStruct
      end

      CARDS = [
        OpenStruct.new(name: "Dark Confidant", colors: ["BLACK"], expansion_sym: "RAV"),
      ]

      EXPANSIONS = [
        ExpansionData.new(name: "Ravnica, City of Guilds", sym: "RAV"),
        # This data has an error, for testing null propagation
        ExpansionData.new(name: nil, sym: "XYZ"),
        # This is not allowed by .authorized?,
        ExpansionData.new(name: nil, sym: "NOPE"),
      ]

      field :find, [Entity], null: false, resolve_legacy_instance_method: true do
        argument :id, [ID]
      end

      def find(id:)
        id.map do |ent_id|
          Query::EXPANSIONS.find { |e| e.sym == ent_id } ||
            Query::CARDS.find { |c| c.name == ent_id }
        end
      end

      field :find_many, [Entity, null: true], null: false, resolve_legacy_instance_method: true do
        argument :ids, [ID]
      end

      def find_many(ids:)
        find(id: ids).map { |e| Box.new(value: e) }
      end

      field :field_counter, FieldCounter, null: false, resolve_legacy_instance_method: true
      def field_counter; FieldCounter.generate_tag(context) ; end

      include GraphQL::Types::Relay::HasNodeField
      include GraphQL::Types::Relay::HasNodesField

      class NestedQueryResult < BaseObject
        field :result, String
        field :current_path, [String]
      end

      field :nested_query, NestedQueryResult, resolve_legacy_instance_method: true do
        argument :query, String
      end

      def nested_query(query:)
        result = context.schema.multiplex([{query: query}], context: { allow_pending_thread_state: true }).first
        {
          result: JSON.dump(result),
          current_path: context[:current_path],
        }
      end
    end

    class Counter < BaseObject
      field :value, Integer, null: false, resolve_each: true

      def self.value(object, context)
        object[:counter].value
      end

      def value
        self.class.value(object, context)
      end

      field :lazy_value, Integer, null: false, resolve_legacy_instance_method: true

      def lazy_value
        Box.new { object[:counter].value }
      end

      field :incremented_value, Integer, hash_key: :incremented_value

      field :increment, Counter, null: false, resolve_legacy_instance_method: true

      def increment
        counter = object[:counter]
        v = counter.value += 1
        {
          counter: counter,
          incremented_value: v,
        }
      end
    end

    class Mutation < BaseObject
      field :increment_counter, Counter, null: false, resolve_legacy_instance_method: true

      def increment_counter
        counter = context[:counter]
        v = counter.value += 1
        {
          counter: counter,
          incremented_value: v
        }
      end
    end

    class Schema < GraphQL::Schema
      query(Query)
      mutation(Mutation)
      lazy_resolve(Box, :value)
      use GraphQL::Schema::AlwaysVisible

      def self.object_from_id(id, ctx)
        OpenStruct.new(id: id)
      end

      def self.id_from_object(obj, type, ctx)
        obj.id
      end

      def self.resolve_type(type, obj, ctx)
        FieldCounter
      end

      class EnsureArgsAreObject
        def self.trace(event, data)
          case event
          when "execute_field", "execute_field_lazy"
            args = data[:query].context[:current_arguments]
            if !args.is_a?(GraphQL::Execution::Interpreter::Arguments)
              raise "Expected arguments object, got #{args.class}: #{args.inspect}"
            end
          end
          yield
        end
      end
      tracer EnsureArgsAreObject

      module EnsureThreadCleanedUp
        def execute_multiplex(multiplex:)
          res = super
          runtime_info = Fiber[:__graphql_runtime_info]
          if !runtime_info.nil? && runtime_info != {}
            if !multiplex.context[:allow_pending_thread_state]
              # `nestedQuery` can allow this
              raise "Query did not clean up runtime state, found: #{runtime_info.inspect}"
            end
          end
          res
        end
      end
      trace_with(EnsureThreadCleanedUp)
    end
  end

  def exec_query(...)
    InterpreterTest::Schema.execute(...)
  end

  it "runs a query" do
    query_string = <<-GRAPHQL
    query($expansion: String!, $id1: ID!, $id2: ID!){
      card(name: "Dark Confidant") {
        colors
        expansion {
          ... {
            name
          }
          cards {
            name
          }
        }
      }
      expansion(sym: $expansion) {
        ... ExpansionFields
      }
      find(id: [$id1, $id2]) {
        __typename
        ... on Card {
          name
        }
        ... on Expansion {
          sym
        }
      }
    }

    fragment ExpansionFields on Expansion {
      cards {
        name
      }
    }
    GRAPHQL

    vars = {expansion: "RAV", id1: "Dark Confidant", id2: "RAV"}
    result = exec_query(query_string, variables: vars)
    assert_equal ["BLACK"], result["data"]["card"]["colors"]
    assert_equal "Ravnica, City of Guilds", result["data"]["card"]["expansion"]["name"]
    assert_equal [{"name" => "Dark Confidant"}], result["data"]["card"]["expansion"]["cards"]
    assert_equal [{"name" => "Dark Confidant"}], result["data"]["expansion"]["cards"]
    expected_abstract_list = [
      {"__typename" => "Card", "name" => "Dark Confidant"},
      {"__typename" => "Expansion", "sym" => "RAV"},
    ]
    assert_equal expected_abstract_list, result["data"]["find"]
    assert_nil Fiber[:__graphql_runtime_info]
  end

  it "runs a nested query and maintains proper state" do
    exec_next_TODO "requires context[:current_path]"
    query_str = "query($queryStr: String!) { nestedQuery(query: $queryStr) { result currentPath } }"
    result = exec_query(query_str, variables: { queryStr: "{ __typename }" })
    assert_equal '{"data":{"__typename":"Query"}}', result["data"]["nestedQuery"]["result"]
    assert_equal ["nestedQuery"], result["data"]["nestedQuery"]["currentPath"]
    assert_nil Fiber[:__graphql_runtime_info]
  end

  it "runs mutation roots atomically and sequentially" do
    query_str = <<-GRAPHQL
    mutation {
      i1: incrementCounter { value lazyValue
        i2: increment { value incrementedValue lazyValue }
        i3: increment { value incrementedValue lazyValue }
      }
      i4: incrementCounter { value incrementedValue lazyValue }
      i5: incrementCounter { value incrementedValue lazyValue }
    }
    GRAPHQL

    result = exec_query(query_str, context: { counter: OpenStruct.new(value: 0) })
    expected_data = {
      "i1" => {
        "value" => 1,
        # All of these get `3` as lazy value. They're resolved together,
        # since they aren't _root_ mutation fields.
        "lazyValue" => 3,
        "i2" => { "value" => 2, "incrementedValue" => 2, "lazyValue" => 3 },
        "i3" => { "value" => 3, "incrementedValue" => 3, "lazyValue" => 3 },
      },
      "i4" => { "value" => 4, "incrementedValue" => 4, "lazyValue" => 4},
      "i5" => { "value" => 5, "incrementedValue" => 5, "lazyValue" => 5},
    }
    assert_graphql_equal expected_data, result["data"]
  end

  it "runs skip and include" do
    query_str = <<-GRAPHQL
    query($truthy: Boolean!, $falsey: Boolean!){
      exp1: expansion(sym: "RAV") @skip(if: true) { name }
      exp2: expansion(sym: "RAV") @skip(if: false) { name }
      exp3: expansion(sym: "RAV") @include(if: true) { name }
      exp4: expansion(sym: "RAV") @include(if: false) { name }
      exp5: expansion(sym: "RAV") @include(if: $truthy) { name }
      exp6: expansion(sym: "RAV") @include(if: $falsey) { name }
    }
    GRAPHQL

    vars = {truthy: true, falsey: false}
    result = exec_query(query_str, variables: vars)
    expected_data = {
      "exp2" => {"name" => "Ravnica, City of Guilds"},
      "exp3" => {"name" => "Ravnica, City of Guilds"},
      "exp5" => {"name" => "Ravnica, City of Guilds"},
    }
    assert_graphql_equal expected_data, result["data"]
    assert_nil Fiber[:__graphql_runtime_info]
  end

  describe "runtime info in context" do
    it "is available" do
      exec_next_TODO "requires runtime info"
      res = exec_query <<-GRAPHQL
      {
        fieldCounter {
          runtimeInfo(a: 1, b: 2)
          fieldCounter {
            runtimeInfo
            lazyRuntimeInfo(a: 1)
          }
        }
      }
      GRAPHQL

      assert_equal '<"field_counter_1"> ["fieldCounter", "runtimeInfo"] -> FieldCounter.runtimeInfo(2)', res["data"]["fieldCounter"]["runtimeInfo"]
      # These are both `field_counter_2`, but one is lazy
      assert_equal '<"field_counter_2"> ["fieldCounter", "fieldCounter", "runtimeInfo"] -> FieldCounter.runtimeInfo(0)', res["data"]["fieldCounter"]["fieldCounter"]["runtimeInfo"]
      assert_equal '<"field_counter_2"> ["fieldCounter", "fieldCounter", "lazyRuntimeInfo"] -> FieldCounter.lazyRuntimeInfo(1)', res["data"]["fieldCounter"]["fieldCounter"]["lazyRuntimeInfo"]
    end
  end

  describe "when a field is missing and validate: false" do
    it "raises a useful error" do
      err = assert_raises GraphQL::Error do
        exec_query("{ nonsense }", validate: false)
      end
      assert_equal "No field definition found for Query.nonsense (at [1, 3])", err.message
    end
  end

  describe "null propagation" do
    it "propagates nulls" do
      query_str = <<-GRAPHQL
      {
        expansion(sym: "XYZ") {
          name
          sym
          lazySym
        }
      }
      GRAPHQL

      res = exec_query(query_str)
      # Although the expansion was found, its name of `nil`
      # propagated to here
      assert_nil res["data"].fetch("expansion")
      assert_equal ["Cannot return null for non-nullable field Expansion.name"], res["errors"].map { |e| e["message"] }
      assert_nil Fiber[:__graphql_runtime_info]
    end

    it "places errors ahead of data in the response" do
      query_str = <<-GRAPHQL
      {
        expansion(sym: "XYZ") {
          name
        }
      }
      GRAPHQL

      res = exec_query(query_str)
      assert_equal ["errors", "data"], res.keys
    end

    it "propagates nulls in lists" do
      query_str = <<-GRAPHQL
      {
        expansions {
          name
          sym
          lazySym
        }
      }
      GRAPHQL

      res = exec_query(query_str)
      # A null in one of the list items removed the whole list
      assert_nil(res["data"])
    end

    it "works with unions that fail .authorized?" do
      res = exec_query <<-GRAPHQL
      {
        find(id: "NOPE") {
          ... on Expansion {
            sym
          }
        }
      }
      GRAPHQL

      assert_equal ["Cannot return null for non-nullable element of type 'Entity!' for Query.find"], res["errors"].map { |e| e["message"] }
    end

    it "works with lists of unions" do
      res = exec_query <<-GRAPHQL
      {
        findMany(ids: ["RAV", "NOPE", "BOGUS"]) {
          ... on Expansion {
            sym
          }
        }
      }
      GRAPHQL

      assert_equal 3, res["data"]["findMany"].size
      assert_equal "RAV", res["data"]["findMany"][0]["sym"]
      assert_nil res["data"]["findMany"][1]
      assert_nil res["data"]["findMany"][2]
      assert_equal false, res.key?("errors")

      assert_equal Hash, res["data"].class
      assert_equal Array, res["data"]["findMany"].class
    end
  end

  describe "duplicated fields" do
    it "doesn't run them multiple times" do
      query_str = <<-GRAPHQL
      {
        fieldCounter {
          calls(expected: 1)
          # This should not be called since it matches the above
          calls(expected: 1)
          fieldCounter {
            calls(expected: 2)
          }
          ...ExtraFields
        }
      }
      fragment ExtraFields on FieldCounter {
        fieldCounter {
          # This should not be called since it matches the inline field:
          calls(expected: 2)
          # This _should_ be called
          c3: calls(expected: 3)
        }
      }
      GRAPHQL

      # It will raise an error if it doesn't match the expectation
      res = exec_query(query_str, context: { calls: 0 })
      assert_equal 3, res["data"]["fieldCounter"]["fieldCounter"]["c3"]
    end
  end

  describe "backwards compatibility" do
    it "handles a legacy nodes field" do
      res = exec_query('{ node(id: "abc") { id } }')
      assert_equal "abc", res["data"]["node"]["id"]

      res = exec_query('{ nodes(ids: ["abc", "xyz"]) { id } }')
      assert_equal ["abc", "xyz"], res["data"]["nodes"].map { |n| n["id"] }
    end
  end

  describe "returning raw values" do
    it "returns raw value" do
      query_str = <<-GRAPHQL
      {
        expansionRaw {
          name
          sym
          alwaysCachedValue
        }
      }
      GRAPHQL

      res = exec_query(query_str)
      assert_equal({ sym: "RAW", name: "Raw expansion", always_cached_value: 42 }, res["data"]["expansionRaw"])
    end
  end

  describe "returning raw values and resolved fields" do
    it "returns raw value" do
      query_str = <<-GRAPHQL
      {
        expansionRaw {
          name
          sym
          alwaysCachedValue
        }
      }
      GRAPHQL

      res = exec_query(query_str)
      assert_equal({ sym: "RAW", name: "Raw expansion", always_cached_value: 42 }, res["data"]["expansionRaw"])
    end
  end

  describe "Lazy skips" do
    class LazySkipSchema < GraphQL::Schema
      class Query < GraphQL::Schema::Object
        def self.authorized?(obj, ctx)
          -> { true }
        end
        field :skip, String, resolve_legacy_instance_method: true

        def skip
          context.skip
        end

        field :lazy_skip, String, resolve_legacy_instance_method: true
        def lazy_skip
          -> { context.skip }
        end

        field :mixed_skips, [String], resolve_legacy_instance_method: true
        def mixed_skips
          [
            "a",
            context.skip,
            "c",
            -> { context.skip },
            "e",
          ]
        end
      end

      class NothingSubscription < GraphQL::Schema::Subscription
        field :nothing, String, hash_key: :nothing
        def authorized?(*)
          -> { true }
        end

        def update
          { nothing: object }
        end
      end

      class Subscription < GraphQL::Schema::Object
        field :nothing, subscription: NothingSubscription
      end

      query Query
      subscription Subscription
      use InMemoryBackend::Subscriptions, extra: nil
      lazy_resolve Proc, :call
    end

    it "skips properly" do
      res = LazySkipSchema.execute("{ skip }")
      assert_equal({}, res["data"])
      refute res.key?("errors")

      res = LazySkipSchema.execute("{ mixedSkips }")
      assert_equal({ "mixedSkips" => ["a", "c", "e"] }, res["data"])
      refute res.key?("errors")

      res = LazySkipSchema.execute("{ lazySkip }")
      assert_equal({}, res["data"])
      refute res.key?("errors")

      res = LazySkipSchema.execute("subscription { nothing { nothing } }")
      assert_equal({}, res["data"])
      refute res.key?("errors")
      # Make sure an update works properly
      LazySkipSchema.subscriptions.trigger(:nothing, {}, :nothing_at_all)
      _key, updates = LazySkipSchema.subscriptions.deliveries.first
      assert_equal "nothing_at_all", updates[0]["data"]["nothing"]["nothing"]
    end
  end

  describe "GraphQL::ExecutionErrors from connection fields" do
    module ConnectionErrorTest
      class BaseField < GraphQL::Schema::Field
        def authorized?(obj, args, ctx)
          ctx[:authorized_calls] ||= 0
          ctx[:authorized_calls] += 1
          raise GraphQL::ExecutionError, "#{name} is not authorized"
        end
      end

      class BaseConnection < GraphQL::Types::Relay::BaseConnection
        node_nullable(false)
        edge_nullable(false)
        edges_nullable(false)
      end

      class BaseEdge < GraphQL::Types::Relay::BaseEdge
        node_nullable(false)
      end

      class Thing < GraphQL::Schema::Object
        field_class BaseField
        connection_type_class BaseConnection
        edge_type_class BaseEdge
        field :title, String, null: false, hash_key: :title
        field :body, String, null: false, hash_key: :body
      end

      class Query < GraphQL::Schema::Object
        field :things, Thing.connection_type, resolve_static: true
        field :other_things, Thing.connection_type, resolve_static: :things
        field :non_null_things, Thing.connection_type, null: false, resolve_static: :things
        field :non_null_other_things, Thing.connection_type, null: false, resolve_static: :things

        def self.things(context)
          [{title: "a"}, {title: "b"}, {title: "c"}]
        end

        def things
          self.class.things(context)
        end

        def other_things
          self.class.things(context)
        end

        def non_null_other_things
          self.class.things(context)
        end

        def non_null_things
          self.class.things(context)
        end

        field :thing, Thing, null: false, resolve_static: true

        def self.thing(context)
          {
            title: "a",
            body: "b",
          }
        end

        def thing
          self.class.things(context)
        end
      end

      class Schema < GraphQL::Schema
        query Query
      end
    end

    it "works on different branches" do
      res = ConnectionErrorTest::Schema.execute("{ things { nodes { title } } otherThings { nodes { title } }  }")
      assert_equal({ "things" => nil, "otherThings" => nil }, res["data"])
      assert_equal [["things", "nodes", 0, "title"], ["otherThings", "nodes", 0, "title"]], res["errors"].map { |e| e["path"] }
      assert_equal 2, res.context[:authorized_calls]
    end

    it "Does non-null propagation across branches" do
      res = ConnectionErrorTest::Schema.execute("{ nonNullThings { nodes { title } } nonNullOtherThings { nodes { title } }  }")
      assert_nil res.fetch("data")
      expected_error_paths = if_exec_next([
        ["nonNullThings", "nodes", 0, "title"]
      ], [
        ["nonNullThings", "nodes", 0, "title"],
        ["nonNullOtherThings", "nodes", 0, "title"]
      ])
      assert_equal expected_error_paths, res["errors"].map { |e| e["path"] }
      assert_equal if_exec_next(1, 2), res.context[:authorized_calls]
    end

    it "returns only 1 error and stops resolving fields after that" do
      res = ConnectionErrorTest::Schema.execute("{ things { nodes { title } } }")
      assert_equal [["things", "nodes", 0, "title"]], res["errors"].map { |e| e["path"] }
      assert_equal 1, res.context[:authorized_calls]

      res = ConnectionErrorTest::Schema.execute("{ things { edges { node { title } } } }")
      assert_equal [["things", "edges", 0, "node", "title"]], res["errors"].map { |e| e["path"] }
      assert_equal 1, res.context[:authorized_calls]

      res = ConnectionErrorTest::Schema.execute("{ thing { title body } }")
      assert_equal [["thing", "title"]], res["errors"].map { |e| e["path"] }
      assert_equal 1, res.context[:authorized_calls]
    end
  end

  describe "GraphQL::ExecutionErrors from non-null list fields" do
    module ListErrorTest
      class BaseField < GraphQL::Schema::Field
        def authorized?(*)
          raise GraphQL::ExecutionError, "#{name} is not authorized"
        end
      end

      class Thing < GraphQL::Schema::Object
        field_class BaseField
        field :title, String, null: false, hash_key: :title
      end

      class Query < GraphQL::Schema::Object
        field :things, [Thing], null: false, resolve_static: true

        def self.things(context)
          [{title: "a"}, {title: "b"}, {title: "c"}]
        end

        def things
          self.class.things(context)
        end
      end

      class Schema < GraphQL::Schema
        query Query
      end
    end

    it "returns only 1 error" do
      res = ListErrorTest::Schema.execute("{ things { title } }")
      assert_equal 1, res["errors"].size
    end
  end

  describe "Invalid null from raised execution error doesn't halt parent fields" do
    class RaisedErrorSchema < GraphQL::Schema
      module Iface
        include GraphQL::Schema::Interface

        field :bar, String, null: false
      end

      class Txn < GraphQL::Schema::Object
        field :fails, String, null: false, resolve_static: true

        def self.fails(context)
          raise GraphQL::ExecutionError, "boom"
        end

        def fails
          self.class.fails(context)
        end
      end

      class Concrete < GraphQL::Schema::Object
        implements Iface

        field :txn, Txn, resolve_static: true

        def self.txn(context)
          {}
        end

        def txn
          {}
        end

        field :msg, String, resolve_static: true

        def self.msg(context)
          "THIS SHOULD SHOW UP"
        end

        def msg
          self.class.msg(context)
        end
      end

      class Query < GraphQL::Schema::Object
        field :iface, Iface, resolve_static: true

        def self.iface(context)
          {}
        end

        def iface
          {}
        end
      end

      query(Query)
      orphan_types([Concrete])

      def self.resolve_type(type, obj, ctx)
        Concrete
      end
    end

    it "resolves fields on the parent object" do
      querystring = """
      {
        iface {
          ... on Concrete {
            txn {
              fails
            }
            msg
          }
        }
      }
      """

      result = RaisedErrorSchema.execute(querystring)
      expected_result = {
        "errors" => [
          {
            "message"=>"boom",
            "locations"=>[{"line"=>6, "column"=>15}],
            "path"=>["iface", "txn", "fails"]
          },
        ],
        "data" => {
          "iface" => { "txn" => nil, "msg" => "THIS SHOULD SHOW UP" },
        },
      }
      assert_graphql_equal expected_result, result.to_h
    end
  end

  it "supports extras: [:parent]" do
    exec_next_WONTFIX "Not possible in batching"

    query_str = <<-GRAPHQL
    {
      card(name: "Dark Confidant") {
        parentClassName
      }
      expansion(sym: "RAV") {
        cards {
          parentClassName
        }
      }
    }
    GRAPHQL
    res = exec_query(query_str, context: { calls: 0 })

    assert_equal "NilClass", res["data"]["card"].fetch("parentClassName")
    assert_equal "InterpreterTest::Query::ExpansionData", res["data"]["expansion"]["cards"].first["parentClassName"]
  end

  describe "fragment used twice in different ways" do
    class FragmentBugSchema < GraphQL::Schema
      class ProductVariant < GraphQL::Schema::Object
        field :product, "FragmentBugSchema::Product", hash_key: :product
      end

      class Product < GraphQL::Schema::Object
        field :id, ID, hash_key: :id
        field :variants, [ProductVariant], resolve_static: true

        def self.variants(context)
          [{ product: { id: "1" } }]
        end

        def variants
          self.class.variants(context)
        end
      end

      class Query < GraphQL::Schema::Object
        field :variant, ProductVariant, resolve_static: true

        def self.variant(context)
          { product: { id: "1" } }
        end

        def variant
          self.class.variant(context)
        end
      end

      query(Query)
    end

    it "executes successfully" do
      query_str = <<-GRAPHQL
      {
        variant {
          ...variantFields
          ... on ProductVariant {
            product {
              variants {
                ...variantFields
              }
            }
          }
        }
      }

      fragment variantFields on ProductVariant {
        product {
          id
        }
      }
      GRAPHQL

      res = FragmentBugSchema.execute(query_str).to_h

      expected_result = { "variant" => { "product" => { "id" => "1", "variants" => [ { "product" => { "id" => "1" } } ] } } }
      assert_equal(expected_result, res["data"])
    end
  end

  describe "list arguments with missing variables" do
    class MissingListVariableSchema < GraphQL::Schema
      class Item < GraphQL::Schema::InputObject
        argument :name, String, required: false
      end

      class Slug < GraphQL::Schema::Scalar
        def self.coerce_input(value, _ctx)
          value.downcase
        end
      end

      class Query < GraphQL::Schema::Object
        field :items, String, resolve_legacy_instance_method: true do
          argument :list, [Item, null: true]
        end

        def items(list:)
          list.map { |i| i&.to_h }.inspect
        end

        field :slugs, String, resolve_legacy_instance_method: true do
          argument :list, [Slug, null: true]
        end

        def slugs(list:)
          list.inspect
        end

        field :json, String, resolve_legacy_instance_method: true do
          argument :list, [GraphQL::Types::JSON, null: true]
        end

        def json(list:)
          list.inspect
        end

        field :matrix, String, resolve_legacy_instance_method: true do
          argument :list, [[Int, null: true], null: true]
        end

        def matrix(list:)
          list.inspect
        end
      end

      query(Query)
    end

    it "uses null for list items that are missing variables" do
      query_str = <<~GRAPHQL
        query($item: Item, $slug: Slug, $json: JSON, $ints: [Int]) {
          items(list: [{ name: "a" }, $item])
          slugs(list: ["Home", $slug])
          json(list: [1, $json])
          matrix(list: [$ints])
        }
      GRAPHQL

      res = MissingListVariableSchema.execute(query_str, variables: {})
      expected_data = {
        "items" => [{ name: "a" }, nil].inspect,
        "slugs" => ["home", nil].inspect,
        "json" => [1, nil].inspect,
        "matrix" => [nil].inspect,
      }
      assert_equal expected_data, res["data"]
    end
  end

  describe "multiplex queries" do
    def exec_multiplex(...)
      InterpreterTest::Schema.multiplex(...)
    end

    it "runs multiplex queries" do
      result = exec_multiplex([
        {
          query: "query Card($name: String!) { card(name: $name) { colors } }",
          variables: { name: "Dark Confidant" },
          operation_name: "Card"
        },
        {
          query: "query Expansion($expansion: String!) { expansion(sym: $expansion) { cards { name } } }",
          variables: { expansion: "RAV" },
          operation_name: "Expansion"
        }
      ])

      assert_equal ["BLACK"], result[0]["data"]["card"]["colors"]
      assert_equal [{"name" => "Dark Confidant"}], result[1]["data"]["expansion"]["cards"]
      assert_nil Fiber[:__graphql_runtime_info]
    end
  end

  describe "when execution raises SystemStackError" do
    class StackErrorSchema < GraphQL::Schema
      class Query < GraphQL::Schema::Object
        field :crash, String

        def crash
          raise SystemStackError, "stack level too deep"
        end
      end

      query(Query)

      def self.query_stack_error(query, err)
        query.context[:stack_error] = err
        super
      end
    end

    it "returns a query error" do
      result = GraphQL::Execution::Interpreter.run_all(
        StackErrorSchema,
        [{ query: "{ crash }" }]
      ).first

      assert_instance_of SystemStackError, result.context[:stack_error]
      assert_equal \
        [{ "message" => "This query is too large to execute." }],
        result["errors"]
    end
  end

  describe "list items with dataloader and current_path usage" do
    class ListBugExampleSchema < GraphQL::Schema
      class PathTest < GraphQL::Schema::Directive
        locations(GraphQL::Schema::Directive::INLINE_FRAGMENT)

        def self.resolve(object, arguments, context)
          context[:test_paths] ||= []
          context[:test_paths] << context[:current_path]
          super
        end
      end

      class DataloadedSource < GraphQL::Dataloader::Source
        def fetch(objects)
          objects.map(&:dataloaded)
        end
      end

      class DataloadedType < GraphQL::Schema::Object
        field :int, Integer
      end

      class SiblingType < GraphQL::Schema::Object
        field :dataloaded, DataloadedType, null: false

        def dataloaded
          dataload(DataloadedSource, object)
        end
      end


      class ChildType < GraphQL::Schema::Object
        field :int, Integer, null: false
      end

      class ParentType < GraphQL::Schema::Object
        field :children, [ChildType], null: false
      end

      class Query < GraphQL::Schema::Object
        field :parent, ParentType do
          argument :name, String
        end

        def parent(name:)
          object.parent
        end

        field :siblings, [SiblingType], null: false
      end

      query(Query)
      use GraphQL::Dataloader
      directive PathTest
    end

    it "correctly provides current_type at selections-level" do
      exec_next_TODO("No context[:current_type] in exec-next")
      query_str = <<~GRAPHQL
      query {
        parent(name: "ABC") {
          children {
            ... @pathTest {
              int
            }
          }
        }
        siblings {
          dataloaded {
            int
          }
        }
      }
      GRAPHQL

      root_value = OpenStruct.new(
        parent: OpenStruct.new(
          children: [
            OpenStruct.new(int: 1),
          ]
        ),
        siblings: [
          OpenStruct.new(dataloaded: OpenStruct.new(int: 2)),
        ]
      )

      result = ListBugExampleSchema.execute(query_str, root_value: root_value)
      expected_result = {
        "data" => {
          "parent" => {"children" => [{"int" => 1}]},
          "siblings" => [{"dataloaded" => {"int" => 2}}]
        }
      }

      assert_graphql_equal expected_result, result
      assert_equal [["parent", "children", 0]], result.context[:test_paths]
    end
  end
end
