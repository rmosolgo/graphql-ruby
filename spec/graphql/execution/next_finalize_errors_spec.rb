# frozen_string_literal: true
require "spec_helper"

describe "Next Execution finalizing errors" do
  class NextFinalizeErrorsSchema < GraphQL::Schema
    class ComparedError < GraphQL::ExecutionError
      def initialize(message, context)
        @context = context
        super(message)
      end

      def eql?(other)
        @context[:comparisons] += 1
        super
      end

      def equal?(other)
        @context[:comparisons] += 1
        super
      end
    end

    class Item < GraphQL::Schema::Object
      field :fails, String, resolve_each: true

      def self.fails(object, context)
        raise ComparedError.new("#{object} failed", context)
      end

      field :required, String, null: false, resolve_each: true

      def self.required(object, context)
        nil
      end
    end

    class Query < GraphQL::Schema::Object
      field :items, [Item, null: true], resolve_static: true

      def self.items(context)
        ["a", "b", "c"]
      end
    end

    query(Query)
    use GraphQL::Execution::Next

    def self.type_error(type_error, context)
      error = ComparedError.new(type_error.message, context)
      error.path = type_error.path
      context.errors << error
      error
    end
  end

  it "adds each raised error without comparing it to the errors already added" do
    result = NextFinalizeErrorsSchema.execute_next("{ items { fails } }", context: { comparisons: 0 })
    assert_equal [{ "fails" => nil }, { "fails" => nil }, { "fails" => nil }], result["data"]["items"]
    assert_equal ["a failed", "b failed", "c failed"], result["errors"].map { |e| e["message"] }
    assert_equal [["items", 0, "fails"], ["items", 1, "fails"], ["items", 2, "fails"]], result["errors"].map { |e| e["path"] }
    assert_equal 0, result.context[:comparisons]
  end

  it "finds the errors for invalid nulls without comparing each one to every list item" do
    result = NextFinalizeErrorsSchema.execute_next("{ items { required } }", context: { comparisons: 0 })
    assert_equal [nil, nil, nil], result["data"]["items"]
    assert_equal [["items", 0, "required"], ["items", 1, "required"], ["items", 2, "required"]], result["errors"].map { |e| e["path"] }
    assert_equal 0, result.context[:comparisons]
  end
end
