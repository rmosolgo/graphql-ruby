# frozen_string_literal: true
require "spec_helper"

describe "Next Execution" do
  class NextExecutionSchema < GraphQL::Schema
    CLEAN_DATA = [
      OpenStruct.new(name: "Legumes", grows_in: ["SPRING", "🌻", "FALL"], species: [OpenStruct.new(name: "Snow Pea")]),
      OpenStruct.new(name: "Nightshades", grows_in: ["🌻"], species: [OpenStruct.new(name: "Tomato")]),
      OpenStruct.new(name: "Curcurbits", grows_in: ["🌻"], species: [OpenStruct.new(name: "Cucumber")])
    ]

    DATA = []

    class Season < GraphQL::Schema::Enum
      value "WINTER"
      value "SPRING"
      value "SUMMER", value: "🌻"
      value "FALL"
    end

    module Nameable
      include GraphQL::Schema::Interface
      field :name, String
    end

    class PlantSpecies < GraphQL::Schema::Object
      implements Nameable
      field :poisonous, Boolean, resolve_static: :all_poisonous

      def self.all_poisonous(_ctx)
        false
      end

      field :family, "NextExecutionSchema::PlantFamily", resolve_each: :resolve_family

      def self.resolve_family(object, context)
        DATA.find { |f| f.species.include?(object) }
      end

      field :grows_in, [Season], resolve_each: :resolve_grows_in

      def self.resolve_grows_in(object, context)
        object.grows_in || []
      end
    end

    class PlantFamily < GraphQL::Schema::Object
      implements Nameable
      field :name, String, null: false
      field :guarded_name, String, resolve_legacy_instance_method: true do
        def authorized?(object, arguments, context)
          object.name != "Legumes"
        end
      end

      def guarded_name
        "legacy-#{object.name}"
      end

      field :grows_in, [Season]
      field :species, [PlantSpecies]
      field :plant_count, Integer, resolve_each: :resolve_plant_count

      def self.resolve_plant_count(objects, context)
        objects.species.length.to_f # let it be coerced to int
      end

      field :first_species_name, String, dig: [:species, 0, :name]
    end

    class Thing < GraphQL::Schema::Union
      possible_types(PlantFamily, PlantSpecies)
    end

    class Query < GraphQL::Schema::Object
      field :families, [PlantFamily], resolve_static: :resolve_families
      field :nullable_families, [PlantFamily, null: true], resolve_static: :resolve_families

      def self.resolve_families(_ctx)
        DATA
      end

      field :str, String, resolve_batch: :all_str

      def self.all_str(objects, context)
        objects.map { |obj| obj.class.name }
      end

      field :find_species, PlantSpecies, resolve_static: :all_find_species do
        argument :name, String
      end

      def self.all_find_species(context, name:)
        species = nil
        DATA.each do |f|
          if (species = f.species.find { |s| s.name == name })
            break
          end
        end
        species
      end

      field :all_things, [Thing], resolve_static: :resolve_all_things

      def self.resolve_all_things(_ctx)
        DATA + DATA.map(&:species).flatten
      end
    end

    class Mutation < GraphQL::Schema::Object
      class CreatePlantInput < GraphQL::Schema::InputObject
        argument :name, String
        argument :family, String
        argument :grows_in, [Season], default_value: ["🌻"]
      end

      field :create_plant, PlantSpecies, resolve_static: :resolve_create_plant do
        argument :input, CreatePlantInput
      end

      def self.resolve_create_plant( _ctx, input:)
        name = input[:name]
        family = input[:family]
        grows_in = input[:grows_in]
        family_obj = DATA.find { |f| f.name == family}
        species_obj = OpenStruct.new(name: name, grows_in: grows_in )
        family_obj.species << species_obj
        species_obj
      end
    end

    query(Query)
    mutation(Mutation)
    use GraphQL::Execution::Next

    def self.resolve_type(abs_type, obj, ctx)
      if obj.respond_to?(:grows_in)
        PlantFamily
      else
        PlantSpecies
      end
    end
  end


  def run_next(...)
    NextExecutionSchema.execute_next(...)
  end

  before do
    NextExecutionSchema::DATA.clear
    NextExecutionSchema::DATA.concat(Marshal.load(Marshal.dump(NextExecutionSchema::CLEAN_DATA)))
  end

  it "runs a query" do
    result = run_next("
    query TestNext($name: String!) {
      str
      families {
        ... on Nameable { name }
        ... on PlantFamily { growsIn }
      }
      families { species { name } }
      t: findSpecies(name: $name) { ...SpeciesInfo  ... NameableInfo }
      c: findSpecies(name: \"Cucumber\") { name ...SpeciesInfo }
      x: findSpecies(name: \"Blue Rasperry\") { name }
      allThings {
        __typename
        ... on Nameable { name }
        ... on PlantFamily { growsIn }
      }
    }

    fragment SpeciesInfo on PlantSpecies {
      poisonous
    }

    fragment NameableInfo on Nameable {
      name
    }
    ", root_value: "Abc", variables: { "name" => "Tomato" })
    expected_result = {
      "data" => {
        "str" => "String",
        "families" => [
          {"name" => "Legumes", "growsIn" => ["SPRING", "SUMMER", "FALL"], "species" => [{"name" => "Snow Pea"}]},
          {"name" => "Nightshades", "growsIn" => ["SUMMER"], "species" => [{"name" => "Tomato"}]},
          {"name" => "Curcurbits", "growsIn" => ["SUMMER"], "species" => [{"name" => "Cucumber"}]}
        ],
        "t" => { "poisonous" => false, "name" => "Tomato" },
        "c" => { "name" => "Cucumber", "poisonous" => false },
        "x" => nil,
        "allThings" => [
          {"__typename" => "PlantFamily", "name" => "Legumes", "growsIn" => ["SPRING", "SUMMER", "FALL"]},
          {"__typename" => "PlantFamily", "name" => "Nightshades", "growsIn" => ["SUMMER"]},
          {"__typename" => "PlantFamily", "name" => "Curcurbits", "growsIn" => ["SUMMER"]},
          {"__typename" => "PlantSpecies", "name" => "Snow Pea"},
          {"__typename" => "PlantSpecies", "name" => "Tomato"},
          {"__typename" => "PlantSpecies", "name" => "Cucumber"},
        ]
      }
    }
    assert_graphql_equal(expected_result, result)
  end

  it "runs mutations in isolation" do
    result = run_next <<~GRAPHQL
    mutation TestSequence {
      p1: createPlant(input: { name: "Eggplant", family: "Nightshades", growsIn: [SUMMER] }) { growsIn family { plantCount } }
      p2: createPlant(input: { name: "Ground Cherry", family: "Nightshades" }) { growsIn family { plantCount } }
      p3: createPlant(input: { name: "Potato", family: "Nightshades", growsIn: [SPRING, SUMMER] }) { growsIn family { plantCount } }
    }
    GRAPHQL

    expected_result = { "data" => {
      "p1" => { "growsIn" => ["SUMMER"], "family" => { "plantCount" => 2 }},
      "p2" => { "growsIn" => ["SUMMER"], "family" => { "plantCount" => 3 }},
      "p3" => { "growsIn" => ["SPRING", "SUMMER"], "family" => { "plantCount" => 4 }}
    } }
    assert_graphql_equal(expected_result, result)
  end

  it "keeps legacy field results aligned after field authorization" do
    result = run_next("{ families { guardedName } }")

    assert_equal \
      [nil, "legacy-Nightshades", "legacy-Curcurbits"],
      result["data"]["families"].map { |family| family["guardedName"] }
  end

  describe "non-null root mutation fields" do
    class NonNullMutationSchema < GraphQL::Schema
      class Query < GraphQL::Schema::Object
        field :i, Integer, null: false, resolve_static: :resolve_i

        def self.resolve_i(_ctx)
          1
        end
      end

      class Mutation < GraphQL::Schema::Object
        RESOLVED_ARGUMENTS = []

        field :do_something, Integer, null: false, resolve_static: :resolve_do_something do
          argument :ok, Boolean
        end

        def self.resolve_do_something(_ctx, ok:)
          RESOLVED_ARGUMENTS << ok
          if ok
            5
          else
            raise GraphQL::ExecutionError, "something went wrong"
          end
        end
      end

      query(Query)
      mutation(Mutation)
      use GraphQL::Execution::Next
    end

    it "returns errors when a non-null root mutation field errors" do
      result = NonNullMutationSchema.execute_next("mutation { doSomething(ok: false) }")
      expected_result = {
        "errors" => [{ "message" => "something went wrong", "locations" => [{ "line" => 1, "column" => 12 }], "path" => ["doSomething"] }],
        "data" => nil,
      }
      assert_graphql_equal(expected_result, result)
    end

    it "runs sibling root mutation fields when one errors" do
      NonNullMutationSchema::Mutation::RESOLVED_ARGUMENTS.clear
      result = NonNullMutationSchema.execute_next(<<~GRAPHQL)
        mutation {
          m1: doSomething(ok: true)
          m2: doSomething(ok: false)
          m3: doSomething(ok: true)
        }
      GRAPHQL
      expected_result = {
        "errors" => [{ "message" => "something went wrong", "locations" => [{ "line" => 3, "column" => 3 }], "path" => ["m2"] }],
        "data" => nil,
      }
      assert_graphql_equal(expected_result, result)
      assert_equal [true, false, true], NonNullMutationSchema::Mutation::RESOLVED_ARGUMENTS
    end
  end

  it "runs introspection" do
    result = run_next(GraphQL::Introspection::INTROSPECTION_QUERY)
    new_schema = GraphQL::Schema.from_introspection(result)
    assert_equal NextExecutionSchema.to_definition, new_schema.to_definition
  end

  it "skips and includes" do
    result = run_next <<~GRAPHQL
    {
      c1: findSpecies(name: "Cucumber") @skip(if: true) { name }
      c2: findSpecies(name: "Cucumber") @include(if: false) { name }
      c3: findSpecies(name: "Cucumber") @skip(if: false) { name }
      c4: findSpecies(name: "Cucumber") @include(if: true) { name }
    }
    GRAPHQL

    expected_result = { "data" => {
      "c3" => {"name" => "Cucumber"},
      "c4" => {"name" => "Cucumber"}
    } }
    assert_equal expected_result, result
  end

  it "runs dig" do
    result = run_next("{ families { firstSpeciesName } }")
    expected_result = {
      "data" => {
        "families" => [
          {"firstSpeciesName" => "Snow Pea"},
          {"firstSpeciesName" => "Tomato"},
          {"firstSpeciesName" => "Cucumber"}
        ]
      }
    }
    assert_graphql_equal(expected_result, result)
  end

  it "runs a query by name" do
    result = run_next <<~GRAPHQL, operation_name: "A"
    query A { a: __typename }
    query B { b: __typename }
    GRAPHQL
    assert_equal({ "a" => "Query" }, result["data"])
  end

  it "does scalar coercion" do
    result = run_next <<~GRAPHQL, variables: { input: { name: :Zucchini, family: "Curcurbits", grows_in: "🌻" }}
    mutation TestCoerce($input: CreatePlantInput!) {
      createPlant(input: $input) {
        name
        growsIn
        family { name }
      }
    }
    GRAPHQL

    expected_result = {"errors" =>
      [{"message" =>
        "Variable $input of type CreatePlantInput! was provided invalid value for name (Could not coerce value \"Zucchini\" to String), grows_in (Field is not defined on CreatePlantInput)",
        "locations" => [{"line" => 1, "column" => 21}],
        "extensions" =>
        {"value" =>
          {"name" => :Zucchini, "family" => "Curcurbits", "grows_in" => "🌻"},
          "problems" =>
          [{"path" => ["name"],
            "explanation" => "Could not coerce value \"Zucchini\" to String"},
            {"path" => ["grows_in"],
            "explanation" => "Field is not defined on CreatePlantInput"}]}}]}
    assert_equal expected_result, result
  end

  it "propagates nulls in lists" do
    NextExecutionSchema::DATA << nil
    result = run_next <<~GRAPHQL
      {
        families { name }
        nullableFamilies { name }
      }
    GRAPHQL

    expected_result = {
      "errors" => [
        {
          "message" => "Cannot return null for non-nullable element of type 'PlantFamily' for Query.families",
          "locations" => [{"line" => 2, "column" => 3}],
          "path" => ["families", 3]
        }
      ],
      "data" => {
        "families" => nil,
        "nullableFamilies" => [
          { "name" => "Legumes" },
          { "name" => "Nightshades" },
          { "name" => "Curcurbits" },
          nil,
        ]
      }
    }
    assert_graphql_equal expected_result, result.to_h
  end

  it "propages nulls in objects" do
    NextExecutionSchema::DATA << OpenStruct.new(
      name: nil,
      species: [OpenStruct.new(name: "Artichoke")]
    )

    result = run_next <<-GRAPHQL
      {
        findSpecies(name: "Artichoke") {
          name
          family { name }
        }
      }
    GRAPHQL

    expected_result = {
      "errors" => [{
        "message" => "Cannot return null for non-nullable field PlantFamily.name",
        "locations" => [{"line" => 4, "column" => 20}],
        "path" => ["findSpecies", "family", "name"]
      }],
      "data" => {
        "findSpecies" => {
          "name" => "Artichoke",
          "family" => nil,
        }
      },
    }
    assert_graphql_equal expected_result, result
  end

  it "propagates nested nulls in objects in lists" do
    NextExecutionSchema::DATA << OpenStruct.new(
      name: nil,
      species: [OpenStruct.new(name: "Artichoke")]
    )

    result = run_next <<-GRAPHQL
      {
        families {
          ...FamilyInfo
        }
      }

      fragment FamilyInfo on PlantFamily {
        species {
          family {
            ... on Nameable { name }
          }
        }
      }
    GRAPHQL

    expected_result = {
      "errors" => [
        {
          "message" => "Cannot return null for non-nullable field PlantFamily.name",
          "locations" => [{"line" => 10, "column" => 31}],
          "path" => ["families", 3, "species", 0, "family", "name"]
        }
      ],
      "data" => {
        "families" => [
          {"species" => [{"family" => {"name" => "Legumes"}}]},
          {"species" => [{"family" => {"name" => "Nightshades"}}]},
          {"species" => [{"family" => {"name" => "Curcurbits"}}]},
          {"species" => [{"family" => nil}]}
        ]
      },
    }
    assert_graphql_equal expected_result, result
  end

  describe "when execution raises SystemStackError" do
    class NextStackErrorSchema < GraphQL::Schema
      class Query < GraphQL::Schema::Object
        field :crash, String, resolve_static: :resolve_crash
        field :ok, String, resolve_static: :resolve_ok

        def self.resolve_crash(_context)
          raise SystemStackError, "stack level too deep"
        end

        def self.resolve_ok(_context)
          "ok"
        end
      end

      query(Query)
      use GraphQL::Execution::Next

      def self.query_stack_error(query, err)
        query.context[:stack_error] = err
        super
      end
    end

    it "returns a query error" do
      result = NextStackErrorSchema.execute_next("{ crash }")

      assert_instance_of SystemStackError, result.context[:stack_error]
      assert_equal \
        [{ "message" => "This query is too large to execute." }],
        result["errors"]
    end

    it "returns query errors for all queries in a multiplex" do
      results = NextStackErrorSchema.multiplex_next([
        { query: "{ ok }" },
        { query: "{ crash }" },
      ])

      expected_result = {
        "errors" => [{ "message" => "This query is too large to execute." }]
      }
      assert_equal [expected_result, expected_result], results.map(&:to_h)
      assert_equal [SystemStackError, SystemStackError], results.map { |result| result.context[:stack_error].class }
      assert_nil Fiber[:__graphql_current_multiplex]
    end
  end

  describe "when an object with an abstract-typed field has an error" do
    class NextAbstractChildSchema < GraphQL::Schema
      class Record
        def strict
          raise GraphQL::ExecutionError, "strict failed"
        end

        def partner
          Other.new
        end
      end

      class Other
        def listed
          false
        end
      end

      class OtherType < GraphQL::Schema::Object
        field :listed, Boolean, null: false
      end

      class RecordType < GraphQL::Schema::Object
        field :strict, String
        field :partner, "NextAbstractChildSchema::Thing", null: false
      end

      class Thing < GraphQL::Schema::Union
        possible_types RecordType, OtherType

        def self.resolve_type(object, context)
          object.is_a?(Record) ? RecordType : OtherType
        end
      end

      class Query < GraphQL::Schema::Object
        field :thing, Thing, null: false
      end

      Root = Struct.new(:thing)

      query(Query)
      use GraphQL::Execution::Next
    end

    it "places the error with the object's own runtime type" do
      query_str = "{ thing { ... on Record { strict partner { ... on Other { listed } } } } }"
      root = NextAbstractChildSchema::Root.new(NextAbstractChildSchema::Record.new)
      legacy_result = NextAbstractChildSchema.execute(query_str, root_value: root).to_h
      next_result = NextAbstractChildSchema.execute_next(query_str, root_value: root).to_h

      expected_result = {
        "errors" => [{ "message" => "strict failed", "locations" => [{ "line" => 1, "column" => 27 }], "path" => ["thing", "strict"] }],
        "data" => { "thing" => { "strict" => nil, "partner" => { "listed" => false } } },
      }
      assert_equal expected_result, legacy_result
      assert_equal expected_result, next_result
    end
  end

  describe "when a non-null field errors after a lazy non-null sibling" do
    class NextLazySiblingErrorSchema < GraphQL::Schema
      class Lazy
        def initialize(&block)
          @block = block
        end

        def value
          @block.call
        end
      end

      class Thing
        def lazy_name
          Lazy.new { "lazy" }
        end

        def boom
          raise GraphQL::ExecutionError, "boom failed"
        end

        def nested
          self
        end
      end

      class NestedType < GraphQL::Schema::Object
        field :boom, String, null: false
      end

      class ThingType < GraphQL::Schema::Object
        field :lazy_name, String, null: false
        field :boom, String, null: false
        field :nested, NestedType, null: false
      end

      class Query < GraphQL::Schema::Object
        field :thing, ThingType
      end

      Root = Struct.new(:thing)

      query(Query)
      lazy_resolve(Lazy, :value)
      use GraphQL::Execution::Next
    end

    def assert_reports_error_and_nulls_thing(query_str, error_path:, column:)
      root = NextLazySiblingErrorSchema::Root.new(NextLazySiblingErrorSchema::Thing.new)
      expected_result = {
        "errors" => [{ "message" => "boom failed", "locations" => [{ "line" => 1, "column" => column }], "path" => error_path }],
        "data" => { "thing" => nil },
      }
      assert_equal expected_result, NextLazySiblingErrorSchema.execute(query_str, root_value: root).to_h
      assert_equal expected_result, NextLazySiblingErrorSchema.execute_next(query_str, root_value: root).to_h
    end

    it "reports the error" do
      assert_reports_error_and_nulls_thing("{ thing { lazyName boom } }", error_path: ["thing", "boom"], column: 20)
    end

    it "reports an error nested under a later sibling" do
      assert_reports_error_and_nulls_thing("{ thing { lazyName nested { boom } } }", error_path: ["thing", "nested", "boom"], column: 29)
    end

    it "reports an error in a later fragment" do
      assert_reports_error_and_nulls_thing("{ thing { ... on Thing { lazyName } ...F } } fragment F on Thing { boom }", error_path: ["thing", "boom"], column: 68)
    end
  end

  it "doesn't use the query trace return value as the result" do
    trace_class = Class.new(GraphQL::Tracing::Trace) do
      def execute_query(query:)
        super
        :trace_return
      end
    end

    result = run_next("{ __typename }", context: { trace: trace_class.new })
    assert_equal({ "data" => { "__typename" => "Query" } }, result.to_h)
  end

  class NextPathlessErrorSchema < GraphQL::Schema
    class Query < GraphQL::Schema::Object
      field :greeting, String, resolve_static: true

      def self.greeting(context)
        context.add_error(GraphQL::ExecutionError.new("added"))
        "hello"
      end

      def greeting
        self.class.greeting(context)
      end

      field :legacy_greeting, String, resolve_legacy_instance_method: true

      def legacy_greeting
        context.add_error(GraphQL::ExecutionError.new("added"))
        "hello"
      end
    end

    query(Query)
    use GraphQL::Execution::Next
  end

  it "returns errors without a path that were added to the context" do
    legacy_result = NextPathlessErrorSchema.execute("{ greeting }").to_h
    next_result = NextPathlessErrorSchema.execute_next("{ greeting }").to_h

    expected_result = {
      "errors" => [{ "message" => "added" }],
      "data" => { "greeting" => "hello" },
    }
    assert_equal expected_result, legacy_result
    assert_equal expected_result, next_result

    legacy_result = NextPathlessErrorSchema.execute("{ legacyGreeting }").to_h
    next_result = NextPathlessErrorSchema.execute_next("{ legacyGreeting }").to_h

    expected_result = {
      "errors" => [{ "message" => "added" }],
      "data" => { "legacyGreeting" => "hello" },
    }
    assert_equal expected_result, legacy_result
    assert_equal expected_result, next_result
  end

  class NextEnumerableListSchema < GraphQL::Schema
    class Item < GraphQL::Schema::Object
      field :n, Int, hash_key: :n
    end

    class Query < GraphQL::Schema::Object
      field :item_set, [Item], resolve_static: true
      field :int_set, [Int], resolve_static: true

      def self.item_set(_ctx)
        Set[{ n: 1 }, { n: 2 }]
      end

      def self.int_set(_ctx)
        Set[3, 4]
      end
    end

    query(Query)
    use GraphQL::Execution::Next
  end

  it "runs lists of non-Array enumerables" do
    result = NextEnumerableListSchema.execute_next("{ itemSet { n } intSet }")
    assert_equal({ "data" => { "itemSet" => [{ "n" => 1 }, { "n" => 2 }], "intSet" => [3, 4] } }, result.to_h)
  end

  class NextListFieldErrorSchema < GraphQL::Schema
    class Thing < GraphQL::Schema::Object
      field :name, String, hash_key: :name
    end

    class UnauthorizedField < GraphQL::Schema::Field
      def authorized?(_obj, _args, _ctx)
        false
      end
    end

    class Query < GraphQL::Schema::Object
      field :broken_list, [String], resolve_static: true
      field :broken_things, [Thing], resolve_static: true
      field :fine, String, resolve_static: true

      field_class UnauthorizedField
      field :unauthorized_list, [String], resolve_static: true

      def self.broken_list(_ctx)
        raise GraphQL::ExecutionError, "broken_list failed"
      end

      def self.broken_things(_ctx)
        raise GraphQL::ExecutionError, "broken_things failed"
      end

      def self.unauthorized_list(_ctx)
        ["unreachable"]
      end

      def self.fine(_ctx)
        "ok"
      end
    end

    def self.unauthorized_field(err)
      raise GraphQL::ExecutionError, "#{err.field.graphql_name} is unauthorized"
    end

    query(Query)
    use GraphQL::Execution::Next
  end

  it "only nulls a list field that returns an error, not its siblings" do
    query_str = "{ brokenList other: brokenList brokenThings { name } unauthorizedList fine }"
    result = NextListFieldErrorSchema.execute_next(query_str).to_h

    assert_equal({ "brokenList" => nil, "other" => nil, "brokenThings" => nil, "unauthorizedList" => nil, "fine" => "ok" }, result["data"])
    assert_equal [["brokenList"], ["other"], ["brokenThings"], ["unauthorizedList"]], result["errors"].map { |e| e["path"] }
  end

  class NextListFieldStepErrorSchema < GraphQL::Schema
    class BoomError < StandardError; end

    class BoomValidator < GraphQL::Schema::Validator
      def validate(_object, _context, _value)
        raise BoomError
      end
    end

    class Thing < GraphQL::Schema::Object
      field :label, String, null: false, resolve_static: true do
        argument :other_id, ID, loads: Thing, as: :other
      end

      def self.label(_ctx, other:)
        other.to_s
      end

      field :sum, Integer, resolve_static: true do
        argument :a, Integer, prepare: ->(_value, _ctx) { raise GraphQL::ExecutionError, "bad a" }
        argument :b, Integer, prepare: ->(_value, _ctx) { raise GraphQL::ExecutionError, "bad b" }
      end

      field :boom, String, null: false, resolve_static: true, validates: { BoomValidator => {} }

      def self.boom(_ctx)
        "unreachable"
      end

      field :static_error, String, null: false, resolve_static: true

      def self.static_error(_ctx)
        raise GraphQL::ExecutionError, "static"
      end
    end

    class Query < GraphQL::Schema::Object
      field :things, [Thing, null: true], null: false, resolve_static: true

      def self.things(_ctx)
        [{}, {}]
      end
    end

    query(Query)
    use GraphQL::Execution::Next

    rescue_from(BoomError) { raise GraphQL::ExecutionError, "boom" }

    def self.object_from_id(_id, _ctx)
      nil
    end
  end

  it "reports a field step error for every object in a list" do
    { "label" => 'label(otherId: "missing")', "boom" => "boom", "staticError" => "staticError" }.each do |key, selection|
      result = NextListFieldStepErrorSchema.execute_next("{ things { #{selection} } }").to_h
      assert_equal({ "things" => [nil, nil] }, result["data"], key)
      assert_equal [["things", 0, key], ["things", 1, key]], result["errors"].map { |e| e["path"] }, key
    end
  end

  it "reports every argument error for every object in a list" do
    result = NextListFieldStepErrorSchema.execute_next("{ things { sum(a: 1, b: 2) } }").to_h
    assert_equal [[0, "bad a"], [0, "bad b"], [1, "bad a"], [1, "bad b"]], result["errors"].map { |e| [e["path"][1], e["message"]] }
  end

  if testing_rails?
    describe "lists of ActiveRecord relations" do
      class NextRelationListSchema < GraphQL::Schema
        class BookTitle < GraphQL::Schema::Scalar
          def self.coerce_result(book, _ctx)
            book.title
          end
        end

        class Book < GraphQL::Schema::Object
          field :title, String
        end

        class Author < GraphQL::Schema::Object
          field :name, String
          field :books, [Book]
          field :book_titles, [BookTitle], method: :books
        end

        class Query < GraphQL::Schema::Object
          field :authors, [Author], resolve_static: true

          def self.authors(_ctx)
            ::Author.all
          end

          def authors
            self.class.authors(context)
          end
        end

        query(Query)
        use GraphQL::Execution::Next
      end

      def run_and_log_sql(query_str, engine)
        sql = []
        log_sql = ->(*, payload) { sql << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
        result = ActiveSupport::Notifications.subscribed(log_sql, "sql.active_record") do
          NextRelationListSchema.public_send(engine, query_str)
        end
        [result.to_h, sql]
      end

      it "loads unloaded relations without counting them first" do
        ["{ authors { name books { title } } }", "{ authors { name bookTitles } }"].each do |query_str|
          legacy_result, legacy_sql = run_and_log_sql(query_str, :execute)
          next_result, next_sql = run_and_log_sql(query_str, :execute_next)

          assert_equal legacy_result, next_result
          assert_equal 4, next_result["data"]["authors"].size
          assert_equal [], next_sql.grep(/COUNT/), query_str
          assert_equal legacy_sql.size, next_sql.size, query_str
        end
      end
    end
  end
end
