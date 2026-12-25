# frozen_string_literal: true
require "spec_helper"

describe "Skipping lazy fields in fragments with runtime directives" do
  class SkipInDirectiveFragmentSchema < GraphQL::Schema
    class LazyValue
      def initialize(&block)
        @block = block
      end

      def value
        @block.call
      end
    end

    class Wrap < GraphQL::Schema::Directive
      locations INLINE_FRAGMENT, FRAGMENT_SPREAD

      def self.resolve(_object, _arguments, _context)
        yield
      end
    end

    class Query < GraphQL::Schema::Object
      field :lazy_skip, Integer
      field :lazy_skip_required, Integer, null: false
      field :lazy_int, Integer
      field :nested, Query

      def lazy_skip
        LazyValue.new { context.skip }
      end

      def lazy_skip_required
        LazyValue.new { context.skip }
      end

      def lazy_int
        LazyValue.new { 1 }
      end

      def nested
        LazyValue.new { :nested }
      end
    end

    query(Query)
    directive(Wrap)
    lazy_resolve(LazyValue, :value)
  end

  before do
    exec_next_WONTFIX("This tests the interpreter's result hashes")
  end

  def assert_data(expected_data, query_string)
    result = SkipInDirectiveFragmentSchema.execute(query_string)
    assert_equal({ "data" => expected_data }, result.to_h)
  end

  it "removes the field from the response" do
    assert_data({}, "{ ... @wrap { lazySkip } }")
    assert_data({}, "{ ... @wrap { lazySkipRequired } }")
    assert_data({}, "{ ...F @wrap } fragment F on Query { lazySkip }")
  end

  it "keeps the other fields" do
    assert_data({ "before" => 1, "inside" => 1, "after" => 1 }, "{ before: lazyInt ... @wrap { lazySkip inside: lazyInt } after: lazyInt }")
  end

  it "works in nested objects and nested fragments" do
    assert_data({ "nested" => { "lazyInt" => 1 } }, "{ nested { ... @wrap { lazySkip lazyInt } } }")
    assert_data({ "lazyInt" => 1 }, "{ ... @wrap { ... @wrap { lazySkip lazyInt } } }")
  end
end
