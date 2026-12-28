# frozen_string_literal: true
require "spec_helper"

describe GraphQL::Execution::InputValues do
  class InputValuesTestSchema < GraphQL::Schema
    class TestStatus < GraphQL::Schema::Enum
      value :ACTIVE
      value :INACTIVE
    end

    class TestInput < GraphQL::Schema::InputObject
      argument :string, String, required: false
      argument :float, Float, required: false
      argument :int, Int, required: false
      argument :enum, TestStatus, required: false
    end

    class Mutation < GraphQL::Schema::Object
      field :test_input, Boolean do
        argument :input, TestInput, required: false
      end

      field :test_list_input, Boolean do
        argument :input, [TestInput, null: true], required: false
      end

      field :test_many_arguments, Boolean do
        8.times do |i|
          argument :"arg#{i}", String, required: false
        end
      end
    end

    mutation(Mutation)
    query(Mutation) # Just to have something
  end

  def get_input_values(query_string: nil, variables_string: nil, variables: nil)
    query_string ||= "query#{variables_string ? "(#{variables_string})" : ""} { __typename }"
    query = GraphQL::Query.new(InputValuesTestSchema, query_string, validate: false, variables: variables)
    query.input_values
  end

  def get_argument_nodes(arg_string)
    GraphQL.parse("query @something(#{arg_string}) { t }").definitions.first.directives.first.arguments
  end

  describe "variable values" do
    it "coerces blank variables to an empty hash" do
      input = get_input_values
      assert_equal({}, input.variable_values.to_h)
    end

    it "uses given values or default values" do
      input = get_input_values(variables_string: "$name: String, $count: Int, $average: Float, $isOk: Boolean", variables: { "name" => "hello", "count" => 1, "average" => 3.4, "isOk" => false })
      assert_equal({ "name" => "hello", "count" => 1, "average" => 3.4, "isOk" => false  }, input.variable_values.to_h)

      with_defaults_str = "$name: String = \"def\", $count: Int = 10, $average: Float = 300.4, $isOk: Boolean = true"

      input = get_input_values(variables_string: with_defaults_str, variables: { "name" => "hello", "count" => 1, "average" => 3.4, "isOk" => false })
      assert_equal({ "name" => "hello", "count" => 1, "average" => 3.4, "isOk" => false  }, input.variable_values.to_h)

      input = get_input_values(variables_string: with_defaults_str)
      assert_equal({ "name" => "def", "count" => 10, "average" => 300.4, "isOk" => true  }, input.variable_values.to_h)
    end

    it "adds error when no value is given for a non-null variable" do
      input = get_input_values(variables_string: "$count: Int!", variables: {})
      assert_equal [{
        "message" => "Variable $count of type Int! was provided invalid value",
        "locations" => [{"line" => 1, "column" => 7}],
        "extensions" => { "value" => nil, "problems" => [{"path" => [], "explanation" => "Expected value to not be null"}]}
      }], input.variable_values.errors.map(&:to_h)
    end

    it "adds error when nil is given for a non-null variable" do
      input = get_input_values(variables_string: "$count: Int!", variables: { "count" => nil })
      assert_equal [{
        "message" => "Variable $count of type Int! was provided invalid value",
        "locations" => [{"line" => 1, "column" => 7}],
        "extensions" => { "value" => nil, "problems" => [{"path" => [], "explanation" => "Expected value to not be null"}]}
      }], input.variable_values.errors.map(&:to_h)
    end

    it "adds error when nil is given for nested non-null" do
      input = get_input_values(variables_string: "$count: [Int!]!", variables: { "count" => [nil]})
      assert_equal [{
        "message" => "Variable $count of type [Int!]! was provided invalid value for 0 (Expected value to not be null)",
        "locations" => [{"line" => 1, "column" => 7}],
        "extensions" => { "value" => [nil], "problems" => [{"path" => [0], "explanation" => "Expected value to not be null"}]}
      }], input.variable_values.errors.map(&:to_h)
    end
  end

  describe "argument values" do
    def test_it_produces_argument_values_for_simple_scalars
      vs = "$if: Boolean = false"
      input = get_input_values(variables_string: vs)
      assert_equal_input( { if: false }, input.argument_values(GraphQL::Schema::Directive::Skip, get_argument_nodes("if: $if"), nil))
      assert_equal_input( { if: true }, input.argument_values(GraphQL::Schema::Directive::Skip, get_argument_nodes("if: true"), nil))
    end

    def test_it_produces_argument_values_for_input_objects
      input = get_input_values
      assert_equal_input( {input: { string: "a", enum: "ACTIVE" } }, input.argument_values(InputValuesTestSchema.find("Mutation.testInput"), get_argument_nodes("input: { string: \"a\", enum: ACTIVE }"), nil))
    end

    def test_it_keeps_the_first_duplicate_argument
      input = get_input_values
      argument_strings = [
        'arg0: "first"',
        'arg0: "second"',
      ] + 30.times.map { |i| %(arg#{(i % 7) + 1}: "value") }
      argument_nodes = get_argument_nodes(argument_strings.join(", "))
      argument_values, errors = input.argument_values(InputValuesTestSchema.find("Mutation.testManyArguments"), argument_nodes, nil)

      assert_nil errors
      assert_equal "first", argument_values[:arg0]
    end

    def test_it_works_with_arrays_of_input_objects
      input = get_input_values(variables_string: "$string: String = \"abc\", $string2: String, $input: TestInput!", variables: { string2: "xyz", input: { string: "nested" }})
      assert_equal_input({input: [{}]}, input.argument_values(InputValuesTestSchema.find("Mutation.testListInput"), get_argument_nodes("input: { string: $s }"), nil))
      assert_equal_input({input: [{ string: "Str" }]}, input.argument_values(InputValuesTestSchema.find("Mutation.testListInput"), get_argument_nodes("input: { string: \"Str\" }"), nil))
      assert_equal_input({input: [{ string: "abc" }]}, input.argument_values(InputValuesTestSchema.find("Mutation.testListInput"), get_argument_nodes("input: { string: $string }"), nil))
      assert_equal_input({input: [{ string: "xyz" }]}, input.argument_values(InputValuesTestSchema.find("Mutation.testListInput"), get_argument_nodes("input: { string: $string2 }"), nil))
      assert_equal_input({input: [{ string: "nested" }]}, input.argument_values(InputValuesTestSchema.find("Mutation.testListInput"), get_argument_nodes("input: $input"), nil))
      assert_equal_input({input: [{}, {string: "Str"}, {string: "abc"}, {string: "xyz"}, {string: "nested"}]}, input.argument_values(InputValuesTestSchema.find("Mutation.testListInput"), get_argument_nodes("input: [{string: $s}, {string: \"Str\"}, {string: $string }, { string: $string2 }, $input]"), nil))
    end
  end

  describe "coercion count" do
    class CoercionCountSchema < GraphQL::Schema
      class CountedScalar < GraphQL::Schema::Scalar
        def self.coerce_input(value, ctx)
          ctx[:coerced] << value
          value.to_s.upcase
        end
      end

      class CountedInput < GraphQL::Schema::InputObject
        argument :value, CountedScalar
      end

      class Query < GraphQL::Schema::Object
        field :echo, [String], resolve_static: true do
          argument :value, CountedScalar, required: false
          argument :input, CountedInput, required: false
          argument :values, [CountedScalar], required: false
        end

        def self.echo(context, value: nil, input: nil, values: nil)
          [value, input&.value, *values].compact
        end

        def echo(**kwargs)
          self.class.echo(context, **kwargs)
        end
      end

      query(Query)
      use GraphQL::Execution::Next
    end

    def run_counted(query_str, variables: {})
      context = { coerced: [] }
      result = CoercionCountSchema.execute_next(query_str, variables: variables, context: context)
      [result["data"]["echo"], context[:coerced]]
    end

    it "coerces variable values once" do
      data, coerced = run_counted("query($v: CountedScalar, $i: CountedInput, $vs: [CountedScalar!]) { echo(value: $v, input: $i, values: $vs) }", variables: { "v" => "a", "i" => { "value" => "b" }, "vs" => ["c", "d"] })
      assert_equal ["A", "B", "C", "D"], data
      assert_equal ["a", "b", "c", "d"], coerced
    end

    it "coerces literal values once" do
      data, coerced = run_counted("{ echo(value: \"a\", input: { value: \"b\" }, values: [\"c\", \"d\"]) }")
      assert_equal ["A", "B", "C", "D"], data
      assert_equal ["a", "b", "c", "d"], coerced
    end

    it "coerces each literal once when a field is selected more than once" do
      context = { coerced: [] }
      result = CoercionCountSchema.execute_next("{ a: echo(value: \"a\") b: echo(value: \"b\") }", context: context)
      assert_equal({ "a" => ["A"], "b" => ["B"] }, result["data"])
      assert_equal ["a", "b"], context[:coerced]
    end
  end

  describe "literal validation" do
    it "validates nested input objects in linear time" do
      schema = GraphQL::Schema.from_definition("input In { a: In, b: Int } type Query { f(i: In): Int }")
      depth = 20
      query = GraphQL::Query.new(schema, "{ f(i: #{"{a: " * depth}{b: 1}#{"}" * depth}) }")
      validated = []
      query.input_values.singleton_class.prepend(Module.new do
        define_method(:value_from_ast) do |value_node, type, validate: false|
          validated << value_node if validate && value_node.is_a?(GraphQL::Language::Nodes::InputObject)
          super(value_node, type, validate: validate)
        end
      end)
      assert query.valid?
      # Each object is checked for its own argument, then found again by its parent object
      assert_equal 2 * depth + 1, validated.size
    end
  end

  def assert_equal_input(expected_ruby_hash, graphql_input, path = [])
    if path.empty? && graphql_input.is_a?(Array) && graphql_input.last.nil? && expected_ruby_hash.is_a?(Hash)
      graphql_input = graphql_input.first # ignore the `nil` errors in the multiple return
    end
    case expected_ruby_hash
    when Array
      assert_instance_of Array, graphql_input, "Matches at `#{path.join(".")}`"
      expected_ruby_hash.each_with_index do |next_expected, idx|
        assert_equal_input(next_expected, graphql_input[idx], path + [idx])
      end
    when Hash
      if path.empty?
        assert_instance_of Hash, graphql_input, "Matches at `#{path.join(".")}`"
      else
        assert_kind_of GraphQL::Schema::InputObject, graphql_input, "Matches at `#{path.join(".")}`"
        graphql_input = graphql_input.to_h
      end
      expected_ruby_hash.each do |k, v|
        assert_equal_input(v, graphql_input[k], path + [k])
      end
    else
      assert_equal expected_ruby_hash, graphql_input, "Matches at `#{path.join(".")}`"
    end
  end


end
