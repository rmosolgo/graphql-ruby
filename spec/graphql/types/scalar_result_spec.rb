# frozen_string_literal: true
require "spec_helper"
require "open3"

describe "Numeric result validation" do
  it "keeps the default coercion rules" do
    assert_equal 1, GraphQL::Types::Int.coerce_isolated_result(1.5)
    assert_equal 0.0, GraphQL::Types::Float.coerce_isolated_result("abc")
    assert_equal true, GraphQL::Types::Boolean.coerce_isolated_result(0)
  end

  it "raises developer errors for lossy numeric results when enabled" do
    # The opt-in applies to the entire process.
    output, status = Open3.capture2e(RbConfig.ruby, "-Ilib", "-e", <<~'SCRIPT')
      require "graphql/testing/validate_numeric_results"

      class Query < GraphQL::Schema::Object
        field :ints, [Integer], hash_key: :ints
        field :float, Float, hash_key: :float
        field :boolean, Boolean, hash_key: :boolean
      end

      class Schema < GraphQL::Schema
        query(Query)
        use GraphQL::Execution::Next
      end

      [:execute, :execute_next].each do |method|
        valid = { ints: ["010", 1.0, Rational(6, 2)], float: "1.5", boolean: 0 }
        data = Schema.public_send(method, "{ ints float boolean }", root_value: valid).to_h
        raise data.inspect unless data == { "data" => { "ints" => [10, 1, 3], "float" => 1.5, "boolean" => true } }

        [{ ints: [1, 1.5] }, { ints: ["12abc"] }, { float: "abc" }, { float: "0x10" }].each do |root|
          begin
            Schema.public_send(method, "{ ints float }", root_value: root).to_h
            raise "Expected an error for #{root.inspect}"
          rescue GraphQL::Error => err
            raise if err.is_a?(GraphQL::ExecutionError)
            raise unless err.message.include?(root.key?(:ints) ? "Int" : "Float")
          end
        end
      end
    SCRIPT
    assert status.success?, output
  end
end
