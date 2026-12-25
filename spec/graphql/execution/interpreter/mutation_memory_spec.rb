# frozen_string_literal: true
require "spec_helper"
require "objspace"

describe "Memory held while running mutation root fields" do
  class MutationMemorySchema < GraphQL::Schema
    class Record
      attr_reader :name

      def initialize(name)
        @name = name
      end
    end

    class RecordType < GraphQL::Schema::Object
      field :name, String
    end

    class Mutation < GraphQL::Schema::Object
      field :make_records, [RecordType]
      field :reachable_records, Integer
      field :failing, Integer, null: false

      def make_records
        [Record.new("a"), Record.new("b")]
      end

      def reachable_records
        response = context.namespace(:interpreter_runtime)[:runtime].instance_variable_get(:@response)
        seen = {}.compare_by_identity
        pending = [response]
        while (object = pending.pop)
          next if object.is_a?(Module) || object.is_a?(GraphQL::Query::Context) || object.is_a?(GraphQL::Schema::Field) || seen[object]
          seen[object] = true
          (ObjectSpace.reachable_objects_from(object) || []).each do |child|
            pending << child unless child.is_a?(ObjectSpace::InternalObjectWrapper)
          end
        end
        seen.each_key.count { |object| object.is_a?(Record) }
      end

      def failing
        raise GraphQL::ExecutionError, "Failed"
      end
    end

    class Query < GraphQL::Schema::Object
      field :name, String
    end

    query(Query)
    mutation(Mutation)
    use GraphQL::Dataloader
  end

  before do
    exec_next_WONTFIX("This inspects the interpreter runtime")
  end

  if RUBY_ENGINE == "ruby"
    it "releases the objects of finished root fields" do
      result = MutationMemorySchema.execute("mutation { makeRecords { name } reachableRecords again: makeRecords { name } reachableAgain: reachableRecords }")
      records = [{ "name" => "a" }, { "name" => "b" }]
      expected_data = { "makeRecords" => records, "reachableRecords" => 0, "again" => records, "reachableAgain" => 0 }
      assert_equal expected_data, result["data"]
    end
  end

  it "still propagates nulls from a later root field" do
    result = MutationMemorySchema.execute("mutation { makeRecords { name } failing }")
    assert_nil result["data"]
    assert_equal ["Failed"], result["errors"].map { |error| error["message"] }
  end
end
