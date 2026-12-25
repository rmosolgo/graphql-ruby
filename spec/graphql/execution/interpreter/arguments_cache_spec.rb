# frozen_string_literal: true
require "spec_helper"

describe GraphQL::Execution::Interpreter::ArgumentsCache do
  class ArgumentsCacheSchema < GraphQL::Schema
    class Thing < GraphQL::Schema::Object
      field :static, Integer do
        argument :by, Integer
      end

      field :prepared, Integer do
        argument :by, Integer, prepare: :multiply
      end

      def multiply(value)
        value * object
      end

      def static(by:)
        object * by
      end

      def prepared(by:)
        object * by
      end
    end

    class Query < GraphQL::Schema::Object
      field :things, [Thing]

      def things
        [1, 2, 3]
      end
    end

    query(Query)
    use GraphQL::Dataloader
  end

  before do
    exec_next_WONTFIX("Exec-next doesn't use ArgumentsCache")
  end

  def cached_parents(query, field)
    query.arguments_cache.instance_variable_get(:@storage)[field].keys
  end

  it "shares static arguments without storing the parent objects" do
    query = GraphQL::Query.new(ArgumentsCacheSchema, "{ things { static(by: 2) other: static(by: 3) } }")
    expected_things = [{ "static" => 2, "other" => 3 }, { "static" => 4, "other" => 6 }, { "static" => 6, "other" => 9 }]
    assert_equal expected_things, query.result["data"]["things"]

    field = ArgumentsCacheSchema::Thing.get_field("static")
    assert field.arguments_statically_coercible?
    assert_equal [], cached_parents(query, field)

    ast_node = query.selected_operation.selections.first.selections.first
    cached_arguments = query.arguments_cache.cached_arguments_for(ast_node, field)
    assert_equal({ by: 2 }, cached_arguments.to_h)
    assert_same cached_arguments, query.arguments_cache.fetch(ast_node, field, Object.new)
  end

  it "stores arguments per parent object when they can't be shared" do
    query = GraphQL::Query.new(ArgumentsCacheSchema, "{ things { prepared(by: 2) } }")
    assert_equal [{ "prepared" => 2 }, { "prepared" => 8 }, { "prepared" => 18 }], query.result["data"]["things"]

    field = ArgumentsCacheSchema::Thing.get_field("prepared")
    refute field.arguments_statically_coercible?
    assert_equal 3, cached_parents(query, field).size
  end
end
