# frozen_string_literal: true
require "spec_helper"

describe "Next Execution result building" do
  module NextResultBuilding
    class Color < GraphQL::Schema::Enum
      value "RED", value: :red
      value "GREEN", value: :green
      value "BLUE", value: "blue"
      value "BLACK", value: 0
    end

    class Leaf < GraphQL::Schema::Object
      field :id, Integer, null: false, hash_key: :id
      field :str, String, hash_key: :str
      field :req_str, String, null: false, hash_key: :str
      field :color, Color, hash_key: :color
      field :strs, [String], hash_key: :strs
      field :nullable_strs, [String, null: true], hash_key: :strs
      field :colors, [Color, null: true], hash_key: :colors
      field :matrix, [[Integer, null: true], null: true], hash_key: :matrix
    end

    class AuthorizedLeaf < Leaf
      def self.authorized?(object, context)
        !object[:deny]
      end
    end

    class Query < GraphQL::Schema::Object
      field :leaves, [Leaf, null: true], hash_key: :leaves
      field :leaf, Leaf, hash_key: :leaf
      field :authorized_leaves, [AuthorizedLeaf, null: true], hash_key: :leaves
    end

    module AuthorizedHooksTrace
      def begin_authorized(type, object, context)
        context[:authorized_hooks].push([:begin, type.graphql_name, object[:id]])
        super
      end

      def end_authorized(type, object, context, result)
        context[:authorized_hooks].push([:end, type.graphql_name, object[:id], result])
        super
      end
    end

    class Schema < GraphQL::Schema
      query(Query)
      use GraphQL::Execution::Next
    end

    class LazySchema < Schema
      lazy_resolve(Proc, :call)
    end

    class TracedSchema < LazySchema
      use GraphQL::Dataloader
      trace_with(AuthorizedHooksTrace)
    end
  end

  def exec_next(schema, query_str, root_value, context: {})
    schema.execute_next(query_str, root_value: root_value, context: context).to_h
  end

  # In legacy mode, this checks the same query on the other runtime, too.
  def assert_same_as_execute(schema, query_str, context: {})
    next_result = exec_next(schema, query_str, yield, context: context.dup)
    other_result = schema.execute(query_str, root_value: yield, context: context.dup).to_h
    assert_equal other_result, next_result, "#{schema.name}: #{query_str}"
    next_result
  end

  describe "leaf fields" do
    it "returns scalars, enums, lists and nested lists" do
      root_value = {
        leaf: {
          id: 1, str: "one", color: "blue",
          strs: ["a", "b"], colors: [:red, 0, nil, :green],
          matrix: [[1, nil, 3], nil, []],
        }
      }
      result = exec_next(NextResultBuilding::Schema, "{ leaf { id str reqStr color strs nullableStrs colors matrix } }", root_value)
      expected = {
        "data" => {
          "leaf" => {
            "id" => 1, "str" => "one", "reqStr" => "one", "color" => "BLUE",
            "strs" => ["a", "b"], "nullableStrs" => ["a", "b"], "colors" => ["RED", "BLACK", nil, "GREEN"],
            "matrix" => [[1, nil, 3], nil, []],
          }
        }
      }
      assert_equal expected, result
    end

    it "accepts lists which aren't Arrays" do
      root_value = { leaf: { id: 1, strs: Set.new(["a", "b"]), colors: Set.new([:green, nil, :red]) } }
      result = exec_next(NextResultBuilding::Schema, "{ leaf { strs nullableStrs colors } }", root_value)
      assert_equal({ "strs" => ["a", "b"], "nullableStrs" => ["a", "b"], "colors" => ["GREEN", nil, "RED"] }, result["data"]["leaf"])
    end

    it "handles nils and errors among a field's values" do
      make_root_value = -> {
        {
          leaves: [
            { id: 1, str: "one", color: :red, strs: ["a", nil] },
            { id: 2, str: nil, color: nil, strs: nil },
            { id: 3, str: GraphQL::ExecutionError.new("str-error"), color: GraphQL::ExecutionError.new("color-error"), strs: ["b", GraphQL::ExecutionError.new("item-error")] },
            nil,
            { id: 4, str: "four", color: :green, strs: [] },
          ]
        }
      }

      result = assert_same_as_execute(NextResultBuilding::Schema, "{ leaves { id str color nullableStrs } }", &make_root_value)
      expected_data = [
        { "id" => 1, "str" => "one", "color" => "RED", "nullableStrs" => ["a", nil] },
        { "id" => 2, "str" => nil, "color" => nil, "nullableStrs" => nil },
        { "id" => 3, "str" => nil, "color" => nil, "nullableStrs" => ["b", nil] },
        nil,
        { "id" => 4, "str" => "four", "color" => "GREEN", "nullableStrs" => [] },
      ]
      assert_equal expected_data, result["data"]["leaves"]
      assert_equal ["color-error", "item-error", "str-error"], result["errors"].map { |e| e["message"] }.sort

      result = assert_same_as_execute(NextResultBuilding::Schema, "{ leaves { id reqStr } }", &make_root_value)
      assert_equal [{ "id" => 1, "reqStr" => "one" }, nil, nil, nil, { "id" => 4, "reqStr" => "four" }], result["data"]["leaves"]

      result = assert_same_as_execute(NextResultBuilding::Schema, "{ leaves { id strs } }", &make_root_value)
      assert_equal [{ "id" => 1, "strs" => nil }, { "id" => 2, "strs" => nil }, { "id" => 3, "strs" => nil }, nil, { "id" => 4, "strs" => [] }], result["data"]["leaves"]
    end

    it "raises when a value doesn't belong to the enum" do
      assert_raises(NextResultBuilding::Color::UnresolvedValueError) do
        exec_next(NextResultBuilding::Schema, "{ leaf { color } }", { leaf: { id: 1, color: :purple } })
      end
    end
  end

  describe "when the schema resolves lazy values" do
    it "finds lazies after eager values of the same field" do
      make_root_value = -> {
        {
          leaves: [
            { id: 1, str: "eager", strs: ["a", "b"] },
            { id: 2, str: 2, strs: ["c", -> { "lazy item" }] },
            -> { { id: 3, str: -> { "lazy" }, strs: -> { ["d", -> { "e" }] } } },
            { id: 4, str: "eager again", strs: [-> { "f" }] },
          ]
        }
      }
      result = assert_same_as_execute(NextResultBuilding::LazySchema, "{ leaves { id str strs } }", &make_root_value)
      expected = [
        { "id" => 1, "str" => "eager", "strs" => ["a", "b"] },
        { "id" => 2, "str" => "2", "strs" => ["c", "lazy item"] },
        { "id" => 3, "str" => "lazy", "strs" => ["d", "e"] },
        { "id" => 4, "str" => "eager again", "strs" => ["f"] },
      ]
      assert_equal expected, result["data"]["leaves"]
    end

    it "calls the authorization trace hooks for objects whose type doesn't have an authorized? hook" do
      hooks = []
      root_value = { leaves: [{ id: 1, str: "a" }, nil, { id: 2, str: "b" }], leaf: { id: 3, str: "c" } }
      result = exec_next(NextResultBuilding::TracedSchema, "{ leaves { id str } leaf { id } }", root_value, context: { authorized_hooks: hooks })
      assert_equal({ "leaves" => [{ "id" => 1, "str" => "a" }, nil, { "id" => 2, "str" => "b" }], "leaf" => { "id" => 3 } }, result["data"])
      expected_calls = [
        [:begin, "Leaf", 1], [:end, "Leaf", 1, true],
        [:begin, "Leaf", 2], [:end, "Leaf", 2, true],
        [:begin, "Leaf", 3], [:end, "Leaf", 3, true],
      ]
      assert_equal expected_calls, hooks
    end
  end

  it "checks scoped reauthorization once per type for the whole list" do
    calls = 0
    type = NextResultBuilding::AuthorizedLeaf
    check = -> { calls += 1; true }
    leaves = [{ id: 1 }, { id: 2, deny: true }, { id: 3 }]
    type.stub(:reauthorize_scoped_objects, check) do
      result = exec_next(NextResultBuilding::Schema, "{ authorizedLeaves { id } }", { leaves: leaves })
      assert_equal [{ "id" => 1 }, nil, { "id" => 3 }], result["data"]["authorizedLeaves"]
      assert_equal 1, calls
    end
  end
end
