# frozen_string_literal: true
require "spec_helper"

describe "Next Execution pending steps" do
  class PendingStepsSchema < GraphQL::Schema
    class Name < GraphQL::Schema::Resolver
      type String, null: false

      def ==(other)
        context[:comparisons] += 1
        super
      end

      def resolve
        object[:name]
      end
    end

    class Item < GraphQL::Schema::Object
      field :name, resolver: Name

      def self.authorized?(object, context)
        true
      end
    end

    class Query < GraphQL::Schema::Object
      field :items, [Item], resolve_static: true do
        argument :ids, [ID], loads: Item, as: :items
      end

      def self.items(context, items:)
        items
      end
    end

    query(Query)
    use GraphQL::Execution::Next
    use GraphQL::Dataloader

    def self.object_from_id(id, context)
      { name: id }
    end

    def self.resolve_type(type, object, context)
      Item
    end
  end

  it "finishes list items in order without comparing pending resolvers" do
    result = PendingStepsSchema.execute_next('{ items(ids: ["b", "a", "b"]) { name } }', context: { comparisons: 0 })
    assert_equal [{ "name" => "b" }, { "name" => "a" }, { "name" => "b" }], result["data"]["items"]
    assert_equal 0, result.context[:comparisons]
  end
end
