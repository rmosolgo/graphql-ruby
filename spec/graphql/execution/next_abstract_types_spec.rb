# frozen_string_literal: true
require "spec_helper"

describe "Next Execution with interfaces and unions" do
  module NextAbstractTypes
    module Named
      include GraphQL::Schema::Interface
      field :name, String, hash_key: :name

      def self.resolve_type(object, context)
        Pet.resolve_type(object, context)
      end
    end

    class Cat < GraphQL::Schema::Object
      implements Named
      field :lives, Integer, hash_key: :lives
    end

    class Dog < GraphQL::Schema::Object
      implements Named

      def self.authorized?(object, context)
        !object[:hidden]
      end
    end

    class Rock < GraphQL::Schema::Object
      field :name, String, hash_key: :name
    end

    class Pet < GraphQL::Schema::Union
      possible_types Cat, Dog

      def self.resolve_type(object, context)
        context[:resolved] << object[:name] if context[:resolved]
        case object[:type]
        when :cat then Cat
        when :dog then Dog
        when :boxed then [Cat, object[:value]]
        when :rock then Rock
        end
      end
    end

    class Query < GraphQL::Schema::Object
      field :pets, [Pet, null: true], hash_key: :pets
      field :pet, Pet, hash_key: :pet
      field :nameds, [Named, null: true], hash_key: :pets
    end

    module ResolveTypeHooksTrace
      def begin_resolve_type(type, value, context)
        context[:hooks] << [:begin, type.graphql_name, value[:name]] if context[:hooks]
        super
      end

      def end_resolve_type(type, value, context, resolved_type)
        context[:hooks] << [:end, type.graphql_name, value[:name], resolved_type&.graphql_name] if context[:hooks]
        super
      end
    end

    class Schema < GraphQL::Schema
      query(Query)
      orphan_types(Rock)
      trace_with(ResolveTypeHooksTrace)
      use GraphQL::Execution::Next
    end

    class LazySchema < Schema
      lazy_resolve(Proc, :call)
    end
  end

  PETS_QUERY = "{ pets { __typename ... on Cat { name lives } ... on Dog { name } } }"

  def exec_next(schema, query_str, root_value, context: {})
    schema.execute_next(query_str, root_value: root_value, context: context).to_h
  end

  def pets
    [
      { type: :cat, name: "Tom", lives: 9 },
      nil,
      { type: :dog, name: "Rex" },
      { type: :dog, name: "Cujo", hidden: true },
      { type: :boxed, name: "Box", value: { name: "Schrödinger", lives: 1 } },
      { type: :cat, name: "Felix", lives: 7 },
    ]
  end

  it "returns the same result as the other runtime" do
    expected_pets = [
      { "__typename" => "Cat", "name" => "Tom", "lives" => 9 },
      nil,
      { "__typename" => "Dog", "name" => "Rex" },
      nil,
      { "__typename" => "Cat", "name" => "Schrödinger", "lives" => 1 },
      { "__typename" => "Cat", "name" => "Felix", "lives" => 7 },
    ]
    [NextAbstractTypes::Schema, NextAbstractTypes::LazySchema].each do |schema|
      next_result = exec_next(schema, PETS_QUERY, { pets: pets })
      assert_equal expected_pets, next_result["data"]["pets"], schema.name
      assert_equal schema.execute(PETS_QUERY, root_value: { pets: pets }).to_h, next_result, schema.name

      nameds_query = "{ nameds { __typename name ... on Cat { lives } } }"
      next_result = exec_next(schema, nameds_query, { pets: pets })
      assert_equal expected_pets, next_result["data"]["nameds"], schema.name
      assert_equal schema.execute(nameds_query, root_value: { pets: pets }).to_h, next_result, schema.name
    end
  end

  it "resolves the type of each object once when the type doesn't need authorization" do
    cats = [{ type: :cat, name: "Tom" }, { type: :cat, name: "Felix" }, { type: :boxed, name: "Box", value: { name: "Schrödinger" } }]
    context = { hooks: [], resolved: [] }
    result = exec_next(NextAbstractTypes::Schema, "{ pets { ... on Cat { name } } }", { pets: cats }, context: context)
    assert_equal ["Tom", "Felix", "Schrödinger"], result["data"]["pets"].map { |p| p["name"] }
    assert_equal ["Tom", "Felix", "Box"], context[:resolved]
    expected_hooks = [
      [:begin, "Pet", "Tom"], [:end, "Pet", "Tom", "Cat"],
      [:begin, "Pet", "Felix"], [:end, "Pet", "Felix", "Cat"],
      [:begin, "Pet", "Box"], [:end, "Pet", "Box", "Cat"],
    ]
    assert_equal expected_hooks, context[:hooks]
  end

  it "uses objects which resolve_type replaced with false or nil" do
    [false, nil].each do |new_value|
      result = NextAbstractTypes::Schema.execute_next("{ pet { __typename } }", root_value: { pet: { type: :boxed, name: "Box", value: new_value } })
      assert_equal({ "data" => { "pet" => { "__typename" => "Cat" } } }, result.to_h, "With #{new_value.inspect}")
    end
  end

  it "raises when the resolved type isn't a member of the union or interface" do
    [NextAbstractTypes::Schema, NextAbstractTypes::LazySchema].each do |schema|
      ["{ pets { __typename } }", "{ nameds { __typename } }"].each do |query_str|
        { rock: "`NextAbstractTypes::Rock`", unknown: "`nil`" }.each do |type, received|
          err = assert_raises(GraphQL::UnresolvedTypeError) do
            exec_next(schema, query_str, { pets: [{ type: :cat, name: "Tom" }, { type: type, name: "?" }] })
          end
          assert_includes err.message, "could not be resolved to"
          assert_includes err.message, "(Received: #{received}, Expected: ["
        end
      end
    end
  end
end
