# frozen_string_literal: true
require "spec_helper"

describe GraphQL::Schema::Scalar do
  describe ".path" do
    it "is the name" do
      assert_equal "String", GraphQL::Types::String.path
    end
  end

  describe "in queries" do
    it "becomes output" do
      query_str = <<-GRAPHQL
      {
        find(id: "Musician/Herbie Hancock") {
          ... on Musician {
            name
            favoriteKey
          }
        }
      }
      GRAPHQL

      res = Jazz::Schema.execute(query_str)
      assert_equal "B♭", res["data"]["find"]["favoriteKey"]
    end

    it "handles infinity values" do
      query_str = <<-GRAPHQL
      {
        find(id: 9999.0e9999) {
          __typename
        }
      }
      GRAPHQL

      res = Jazz::Schema.execute(query_str)
      expected_errors = ["Argument 'id' on Field 'find' has an invalid value. Expected type 'ID!'."]
      assert_equal expected_errors, res["errors"].map { |e| e["message"] }
    end

    it "can be input" do
      query_str = <<-GRAPHQL
      {
        inspectKey(key: "F♯") {
          root
          isSharp
          isFlat
        }
      }
      GRAPHQL

      res = Jazz::Schema.execute(query_str)
      key_info = res["data"]["inspectKey"]
      assert_equal "F", key_info["root"]
      assert_equal true, key_info["isSharp"]
      assert_equal false, key_info["isFlat"]
    end

    it "can be nested JSON" do
      query_str = <<-GRAPHQL
      {
        echoJson(input: {foo: [{bar: "baz"}]})
      }
      GRAPHQL

      res = Jazz::Schema.execute(query_str)
      assert_equal({"foo" => [{"bar" => "baz"}]}, res["data"]["echoJson"])
    end

    it "can be a JSON array" do
      query_str = <<-GRAPHQL
      {
        echoFirstJson(input: [{foo: "bar"}, {baz: "boo"}])
      }
      GRAPHQL

      res = Jazz::Schema.execute(query_str)
      assert_equal({"foo" => "bar"}, res["data"]["echoFirstJson"])
    end

    it "can be a JSON array even if the GraphQL type is not an array" do
      query_str = <<-GRAPHQL
      {
        echoJson(input: [{foo: "bar"}])
      }
      GRAPHQL

      res = Jazz::Schema.execute(query_str)
      assert_equal([{"foo" => "bar"}], res["data"]["echoJson"])
    end

    it "can be JSON with a nested enum" do
      query_str = <<-GRAPHQL
      {
        echoJson(input: [{foo: WOODWIND}])
      }
      GRAPHQL

      res = Jazz::Schema.execute(query_str)
      assert_equal([{"foo" => "WOODWIND"}], res["data"]["echoJson"])
    end

    it "cannot be JSON with a nested variable" do
      query_str = <<-GRAPHQL
      {
        echoJson(input: [{foo: $var}])
      }
      GRAPHQL

      res = Jazz::Schema.execute(query_str)
      assert_includes(res["errors"][0]["message"], "Argument 'input' on Field 'echoJson' has an invalid value")
    end

    it "cannot be JSON with a variable inside nested objects" do
      {
        "{ matches: { name: $var } }" => "{matches: {name: $var}}",
        "{ in: { id: [$var] } }" => "{in: {id: [$var]}}",
      }.each do |input, printed_input|
        expected_messages = ["Argument 'input' on Field 'echoJson' has an invalid value (#{printed_input}). Expected type 'JSON!'."]

        res = Jazz::Schema.execute("query($var: JSON!) { echoJson(input: #{input}) }", variables: { "var" => "x" })
        assert_equal expected_messages, res["errors"].map { |err| err["message"] }

        res = Jazz::Schema.execute("query($var: JSON!) { ...F } fragment F on Query { echoJson(input: #{input}) }", variables: { "var" => "x" })
        assert_equal expected_messages, res["errors"].map { |err| err["message"] }
      end
    end
  end

  describe "raising CoercionError" do
    class CoercionErrorSchema < GraphQL::Schema
      class CustomScalar < GraphQL::Schema::Scalar
        def self.coerce_input(val, ctx)
          raise GraphQL::CoercionError, "#{val.inspect} can't be Custom value"
        end

        def self.coerce_result(val, ctx)
          raise GraphQL::CoercionError, "#{val.inspect} can't be Custom value"
        end
      end

      class Query < GraphQL::Schema::Object
        field :f1, String do
          argument :arg, CustomScalar
        end

        field :f2, CustomScalar, resolve_static: true

        def self.f2(_c); "bad"; end

        def f2
          "bad"
        end
      end

      query(Query)
    end

    it "makes a nice validation error for input coercion" do
      result = CoercionErrorSchema.execute("{ f1(arg: \"a\") }")
      expected_error = {
        "message" => "\"a\" can't be Custom value",
        "locations" => [{"line"=>1, "column"=>3}],
        "path" => ["query", "f1", "arg"],
        "extensions" => {
          "code"=>"argumentLiteralsIncompatible",
          "typeName"=>"CoercionError"
        }
      }
      assert_equal [expected_error], result["errors"]
    end

    it "makes a nice validation error for reuslt coercion" do
      result = CoercionErrorSchema.execute("{ f2 }")
      expected_error = {
        "message" => "\"bad\" can't be Custom value",
        "locations" => [{"line"=>1, "column"=>3}],
        "path" => ["f2"],
      }
      assert_equal [expected_error], result["errors"]
    end
  end

  describe "validate_input with good input" do
    let(:result) { GraphQL::Types::Int.validate_input(150, GraphQL::Query::NullContext.instance) }

    it "returns a valid result" do
      assert(result.valid?)
    end
  end

  describe "validate_input with bad input" do
    let(:result) { GraphQL::Types::Int.validate_input("bad num", GraphQL::Query::NullContext.instance) }

    it "returns an invalid result for bad input" do
      assert(!result.valid?)
    end

    it "has one problem" do
      assert_equal(result.problems.length, 1)
    end

    it "has the correct explanation" do
      assert(result.problems[0]["explanation"].include?("Could not coerce value"))
    end

    it "has an empty path" do
      assert(result.problems[0]["path"].empty?)
    end
  end

  describe "Custom scalars" do
    let(:custom_scalar) {
      Class.new(GraphQL::Schema::Scalar) do
        graphql_name "BigInt"
        def self.coerce_input(value, _ctx)
          value =~ /\d+/ ? Integer(value) : nil
        end

        def self.coerce_result(value, _ctx)
          value.to_s
        end
      end
    }
    let(:bignum) { 2 ** 128 }

    it "is not a default scalar" do
      assert_equal(false, custom_scalar.default_scalar?)
    end

    it "coerces nil into nil" do
      assert_nil(custom_scalar.coerce_isolated_input(nil))
    end

    it "coerces input into objects" do
      assert_equal(bignum, custom_scalar.coerce_isolated_input(bignum.to_s))
    end

    it "coerces result value for serialization" do
      assert_equal(bignum.to_s, custom_scalar.coerce_isolated_result(bignum))
    end

    describe "custom scalar errors" do
      let(:result) { custom_scalar.validate_input("xyz", GraphQL::Query::NullContext.instance) }

      it "returns an invalid result" do
        assert !result.valid?
        assert_equal 'Could not coerce value "xyz" to BigInt', result.problems[0]["explanation"]
      end
    end
  end

  it "handles coercing null" do
    class CoerceNullSchema < GraphQL::Schema
      class CustomScalar < GraphQL::Schema::Scalar
        class << self
          def coerce_input(input_value, _context)
            raise GraphQL::CoercionError, "Invalid value: #{input_value.inspect}"
          end
        end
      end

      class QueryType < GraphQL::Schema::Object
        field :hello, String, resolve_static: true do
          argument :input, CustomScalar, required: false
        end

        def self.hello(context, input: nil)
          "hello world"
        end

        def hello(input: nil)
          "hello world"
        end
      end

      query(QueryType)
    end
    result = CoerceNullSchema.execute('{ hello(input: 5) }')
    assert_equal(["Invalid value: 5"], result["errors"].map { |err| err["message"] })

    null_input_result = CoerceNullSchema.execute('{ hello(input: null) }')
    assert_equal(["Invalid value: nil"], null_input_result["errors"].map { |err| err["message"] })
  end

  describe "overriding validate_non_null_input" do
    # https://github.com/rmosolgo/graphql-ruby/issues/5898
    class LenientScalarSchema < GraphQL::Schema
      class Lenient < GraphQL::Schema::Scalar
        def self.coerce_input(value, _ctx)
          return nil if value == "" # blank => nil
          Integer(value)
        rescue ArgumentError
          raise GraphQL::CoercionError, "Invalid lenient value"
        end

        def self.coerce_result(value, _ctx)
          value.to_s
        end

        # Skip up-front validation; let coercion happen at execution time
        def self.validate_non_null_input(_value, _ctx, max_errors: nil)
          GraphQL::Query::InputValidationResult.new
        end
      end

      # Uses the new API: return a coerced value (including nil) from validate_non_null_input
      class BlankToNil < GraphQL::Schema::Scalar
        def self.coerce_input(value, _ctx)
          Integer(value)
        rescue ArgumentError
          raise GraphQL::CoercionError, "Invalid blank-to-nil value"
        end

        def self.coerce_result(value, _ctx)
          value.to_s
        end

        def self.validate_non_null_input(value, ctx, max_errors: nil)
          if value == ""
            GraphQL::Query::InputValidationResult.coerced(nil)
          else
            super
          end
        end
      end

      class Query < GraphQL::Schema::Object
        field :echo, String, null: false, resolve_static: true do
          argument :value, Lenient, required: false
        end

        def self.echo(_context, value: nil)
          value.inspect
        end

        def echo(value: nil)
          self.class.echo(context, value: value)
        end

        field :echo_list, String, null: false, resolve_static: true do
          argument :values, [Lenient, null: true]
        end

        def self.echo_list(_context, values:)
          values.inspect
        end

        def echo_list(values:)
          self.class.echo_list(context, values: values)
        end

        field :echo_blank_to_nil, String, null: false, resolve_static: true do
          argument :value, BlankToNil, required: false
        end

        def self.echo_blank_to_nil(_context, value: nil)
          value.inspect
        end

        def echo_blank_to_nil(value: nil)
          self.class.echo_blank_to_nil(context, value: value)
        end
      end

      query(Query)
    end

    def exec_lenient(value)
      LenientScalarSchema.execute("query($v: Lenient) { echo(value: $v) }", variables: { "v" => value }).to_h
    end

    it "accepts variable values which coerce to nil" do
      assert_equal({ "data" => { "echo" => "nil" } }, exec_lenient(""))
    end

    it "coerces valid variable values" do
      assert_equal({ "data" => { "echo" => "42" } }, exec_lenient("42"))
    end

    it "returns coercion errors at execution time, as field errors" do
      res = exec_lenient("oops")
      assert_nil res["data"]
      assert_equal ["Invalid lenient value"], res["errors"].map { |e| e["message"] }
      assert_equal ["echo"], res["errors"].first["path"]
    end

    it "works the same for literals" do
      res = LenientScalarSchema.execute('{ a: echo(value: "") b: echo(value: "42") }').to_h
      assert_equal({ "data" => { "a" => "nil", "b" => "42" } }, res)

      res = LenientScalarSchema.execute('{ echo(value: "oops") }').to_h
      assert_nil res["data"]
      assert_equal ["Invalid lenient value"], res["errors"].map { |e| e["message"] }
      assert_equal ["echo"], res["errors"].first["path"]
    end

    it "coerces values inside lists at runtime" do
      res = LenientScalarSchema.execute("query($v: [Lenient]!) { echoList(values: $v) }", variables: { "v" => ["", "1"] }).to_h
      assert_equal({ "data" => { "echoList" => "[nil, 1]" } }, res)

      res = LenientScalarSchema.execute('{ echoList(values: ["", "2"]) }').to_h
      assert_equal({ "data" => { "echoList" => "[nil, 2]" } }, res)

      res = LenientScalarSchema.execute("query($v: [Lenient]!) { echoList(values: $v) }", variables: { "v" => ["1", "oops"] }).to_h
      assert_nil res["data"]
      assert_equal ["Invalid lenient value"], res["errors"].map { |e| e["message"] }
      assert_equal ["echoList"], res["errors"].first["path"]
    end

    it "accepts a nil coerced value from InputValidationResult.coerced" do
      query_str = "query($v: BlankToNil) { echoBlankToNil(value: $v) }"
      assert_equal({ "data" => { "echoBlankToNil" => "5" } }, LenientScalarSchema.execute(query_str, variables: { "v" => "5" }).to_h)

      # Execution::Next uses the coerced value from validation.
      # The legacy runtime calls `coerce_input` again at runtime, so `coerce_input` decides.
      blank_to_nil_result = if_exec_next(
        { "data" => { "echoBlankToNil" => "nil" } },
        { "data" => nil, "errors" => [{ "message" => "Invalid blank-to-nil value", "path" => ["echoBlankToNil"] }] },
      )
      [
        LenientScalarSchema.execute(query_str, variables: { "v" => "" }).to_h,
        LenientScalarSchema.execute('{ echoBlankToNil(value: "") }').to_h,
      ].each do |res|
        res["errors"]&.each { |e| e.delete("locations") }
        assert_equal blank_to_nil_result, res
      end

      # Problems from `super` are still variable errors
      res = LenientScalarSchema.execute(query_str, variables: { "v" => "oops" }).to_h
      assert_equal ["Variable $v of type BlankToNil was provided invalid value"], res["errors"].map { |e| e["message"] }
      assert_equal "Invalid blank-to-nil value", res["errors"].first["extensions"]["problems"].first["explanation"]
    end
  end
end
