# frozen_string_literal: true
require "spec_helper"

describe GraphQL::Analysis::QueryComplexity do
  let(:schema) { Class.new(Dummy::Schema) { complexity_cost_calculation_mode(:future) } }
  let(:reduce_result) { GraphQL::Analysis.analyze_query(query, [GraphQL::Analysis::QueryComplexity]) }
  let(:reduce_multiplex_result) {
    GraphQL::Analysis.analyze_multiplex(multiplex, [GraphQL::Analysis::QueryComplexity])
  }
  let(:variables) { {} }
  let(:query_context) { {} }
  let(:query) { GraphQL::Query.new(schema, query_string, context: query_context, variables: variables) }
  let(:multiplex) {
    GraphQL::Execution::Multiplex.new(
      schema: schema,
      queries: [query.dup, query.dup],
      context: {},
      max_complexity: 10
    )
  }

  describe "simple queries" do
    let(:query_string) {%|
      query cheeses {
        # complexity of 3
        cheese1: cheese(id: 1) {
          id
          flavor
          __typename
        }

        # complexity of 4
        cheese2: cheese(id: 2) {
          similarCheese(source: SHEEP) {
            ... on Cheese {
              similarCheese(source: SHEEP) {
                id
              }
            }
          }
        }
      }
    |}

    it "sums the complexity" do
      complexities = reduce_result.first
      assert_equal 8, complexities
    end
  end

  describe "with skip/include" do
    let(:query_string) {%|
      query cheeses($skip: Boolean = false, $include: Boolean = true) {
        fields: cheese(id: 1) {
          flavor
          origin @skip(if: $skip)
          source @include(if: $include)
        }
        inlineFragments: cheese(id: 1) {
          ...on Cheese { flavor }
          ...on Cheese @skip(if: $skip) { origin }
          ...on Cheese @include(if: $include) { source }
        }
        fragmentSpreads: cheese(id: 1) {
          ...Flavorful
          ...Original @skip(if: $skip)
          ...Sourced @include(if: $include)
        }
      }
      fragment Flavorful on Cheese { flavor }
      fragment Original on Cheese { origin }
      fragment Sourced on Cheese { source }
    |}

    it "sums up all included complexities" do
      assert_equal 12, reduce_result.first
    end

    describe "when skipped by directives" do
      let(:variables) { { "skip" => true, "include" => false } }
      it "doesn't include skipped fields and fragments" do
        assert_equal 6, reduce_result.first
      end
    end
  end

  describe "query with fragments" do
    let(:query_string) {%|
      {
        # complexity of 3
        cheese1: cheese(id: 1) {
          id
          flavor
        }

        # complexity of 7
        cheese2: cheese(id: 2) {
          ... cheeseFields1
          ... cheeseFields2
        }
      }

      fragment cheeseFields1 on Cheese {
        similarCow: similarCheese(source: COW) {
          id
          ... cheeseFields2
        }
      }

      fragment cheeseFields2 on Cheese {
        similarSheep: similarCheese(source: SHEEP) {
          id
        }
      }
    |}

    it "counts all fragment usages, not the definitions" do
      complexity = reduce_result.first
      assert_equal 10, complexity
    end

    describe "mutually exclusive types" do
      let(:query_string) {%|
        {
          favoriteEdible {
            # 1 for everybody
            fatContent

            # 1 for everybody
            ... on Edible {
              origin
            }

            # 1 for honey, aspartame
            ... on Sweetener {
              sweetness
            }

            # 2 for milk
            ... milkFields
            # 1 for cheese
            ... cheeseFields
            # 1 for honey
            ... honeyFields
            # 1 for milk + cheese
            ... dairyProductFields
          }
        }

        fragment milkFields on Milk {
          id
          source
        }

        fragment cheeseFields on Cheese {
          source
        }

        fragment honeyFields on Honey {
          flowerType
        }

        fragment dairyProductFields on DairyProduct {
          ... on Cheese {
            flavor
          }

          ... on Milk {
            flavors
          }
        }
      |}

      it "gets the max among options" do
        complexity = reduce_result.first
        assert_equal 6, complexity
      end
    end


    describe "when there are no selections on any object types" do
      let(:query_string) {%|
        {
          # 1 for everybody
          favoriteEdible {
            # 1 for everybody
            fatContent

            # 1 for everybody
            ... on Edible { origin }

            # 1 for honey, aspartame
            ... on Sweetener { sweetness }
          }
        }
      |}

      it "gets the max among interface types" do
        complexity = reduce_result.first
        assert_equal 4, complexity
      end
    end

    describe "redundant fields" do
      let(:query_string) {%|
      {
        favoriteEdible {
          fatContent
          # this is executed separately and counts separately:
          aliasedFatContent: fatContent

          ... on Edible {
            fatContent
          }

          ... edibleFields
        }
      }

      fragment edibleFields on Edible {
        fatContent
      }
      |}

      it "only counts them once" do
        complexity = reduce_result.first
        assert_equal 3, complexity
      end
    end

    describe "redundant fields not within a fragment" do
      let(:query_string) {%|
      {
        cheese {
          id
        }

        cheese {
          id
        }
      }
      |}

      it "only counts them once" do
        complexity = reduce_result.first
        assert_equal 2, complexity
      end
    end
  end

  describe "with recursively reused fragments" do
    class FragmentBombSchema < GraphQL::Schema
      class CountingField < GraphQL::Schema::Field
        def calculate_complexity(query:, nodes:, child_complexity:)
          nodes.size + child_complexity
        end
      end

      class Node < GraphQL::Schema::Object
        graphql_name "ComplexityBombNode"
        field_class CountingField
        field :name, String
        field :a, self
        field :b, self
      end

      class Query < GraphQL::Schema::Object
        field :node, Node
      end

      query(Query)
      complexity_cost_calculation_mode(:future)
      max_complexity(100)
      validate_timeout(0.1)
    end

    class FragmentVisitCounter < GraphQL::Analysis::Analyzer
      def initialize(query)
        super
        @field_count = 0
      end

      def on_enter_field(node, parent, visitor)
        @field_count += 1 unless visitor.skipping?
      end

      def on_enter_fragment_spread(node, parent, visitor)
        false
      end

      def result
        @field_count
      end
    end

    let(:schema) { FragmentBombSchema }
    let(:query_string) do
      fragments = ["fragment F0 on ComplexityBombNode { name }"]
      1.upto(18) do |level|
        fragments << "fragment F#{level} on ComplexityBombNode { a { ...F#{level - 1} } b { ...F#{level - 1} } }"
      end
      "{ node { ...F18 } }\n#{fragments.join("\n")}"
    end

    it "calculates complexity without repeatedly expanding fragments" do
      assert_operator query_string.bytesize, :<, 1_500
      assert query.valid?
      assert_equal 786_431, reduce_result.first

      result = schema.execute(query_string)
      assert_equal "Query has complexity of 786431, which exceeds max complexity of 100", result["errors"].first["message"]

      query_with_siblings = query_string.sub("{ node { ...F18 } }", "{ node { ...F18 @include(if: true) name } }")
      sibling_query = GraphQL::Query.new(schema, query_with_siblings)
      assert sibling_query.valid?
      assert_equal 786_432, GraphQL::Analysis.analyze_query(sibling_query, [GraphQL::Analysis::QueryComplexity]).first
    end

    it "preserves traversal for other analyzers" do
      smaller_query = query_string.sub("{ node { ...F18 } }", "{ node { ...F8 } }")
      query = GraphQL::Query.new(schema, smaller_query)

      complexity, field_count = GraphQL::Analysis.analyze_query(query, [GraphQL::Analysis::QueryComplexity, FragmentVisitCounter])

      assert_equal 767, complexity
      assert_equal 767, field_count
    end

    it "counts a nested spread only once per selection set when reusing fragments" do
      query_string = <<~GRAPHQL
        {
          first: node { ...Outer }
          second: node { ...Outer ...Name }
        }

        fragment Outer on ComplexityBombNode { ...Name }
        fragment Name on ComplexityBombNode { name }
      GRAPHQL
      query = GraphQL::Query.new(schema, query_string)
      assert_equal 4, GraphQL::Analysis.analyze_query(query, [GraphQL::Analysis::QueryComplexity]).first
    end

    it "doesn't mutate cached fragments when their fields are merged" do
      query_with_overlap = <<~GRAPHQL
        {
          first: node { ...Name name }
          second: node { ...Name }
        }

        fragment Name on ComplexityBombNode { name }
      GRAPHQL
      query = GraphQL::Query.new(schema, query_with_overlap)

      assert_equal 5, GraphQL::Analysis.analyze_query(query, [GraphQL::Analysis::QueryComplexity]).first
    end
  end

  describe "relay types" do
    let(:schema) { Class.new(StarWars::Schema) { complexity_cost_calculation_mode(:future) } }
    let(:query) { GraphQL::Query.new(schema, query_string) }
    let(:query_string) {%|
    {
      rebels {
        ships(first: 1) {
          edges {
            node {
              id
            }
          }
          nodes {
            id
          }
          pageInfo {
            hasNextPage
          }
        }
      }
    }
    |}

    it "gets the complexity" do
      complexity = reduce_result.first
      expected_complexity = 1 + # rebels
        1 + # ships
        1 + # edges
        1 + # nodes
        1 + 1 + # pageInfo, hasNextPage
        1 + 1 + 1 # node, id, id
      assert_equal expected_complexity, complexity
    end

    describe "first/last" do
      let(:query_string) {%|
      {
        rebels {
          s1: ships(first: 5) {
            edges {
              node {
                id
              }
            }
            pageInfo {
              hasNextPage
            }
          }

          s2: ships(last: 3) {
            nodes { id }
          }
        }
      }
      |}

      it "uses first/last for calculating complexity" do
        complexity = reduce_result.first

        expected_complexity = (
          1 + # rebels
          (1 + 1 + (5 * 2) + 2) + # s1
          (1 + 1 + (3 * 1) + 0) # s2
        )
        assert_equal expected_complexity, complexity
      end
    end

    describe "Field-level max_page_size" do
      let(:query_string) {%|
      {
        rebels {
          ships {
            nodes { id }
          }
        }
      }
      |}

      it "uses field max_page_size" do
        complexity = reduce_result.first
        assert_equal 1 + 1 + 1 + (1000 * 1), complexity
      end
    end

    describe "Schema-level default_max_page_size" do
      let(:query_string) {%|
      {
        rebels {
          bases {
            nodes { id }
            totalCount
          }
        }
      }
      |}

      it "uses schema default_max_page_size" do
        complexity = reduce_result.first
        assert_equal 1 + 1 + 1 + (3 * 1) + 1, complexity
      end
    end

    describe "Field-level default_page_size" do
      let(:query_string) {%|
      {
        rebels {
          shipsWithDefaultPageSize {
            nodes { id }
          }
        }
      }
      |}

      it "uses field default_page_size" do
        complexity = reduce_result.first
        assert_equal 1 + 1 + 1 + (500 * 1), complexity
      end
    end

    describe "Schema-level default_page_size" do
      let(:schema) { Class.new(StarWars::SchemaWithDefaultPageSize) { complexity_cost_calculation_mode(:future) } }
      let(:query) { GraphQL::Query.new(schema, query_string) }
      let(:query_string) {%|
      {
        rebels {
          bases {
            nodes { id }
            totalCount
          }
        }
      }
      |}

      it "uses schema default_page_size" do
        complexity = reduce_result.first
        assert_equal 1 + 1 + 1 + (2 * 1) + 1, complexity
      end
    end
  end

  describe "calculation complexity for a multiplex" do
    let(:query_string) {%|
      query cheeses {
        cheese(id: 1) {
          id
          flavor
          source
        }
      }
    |}


    it "sums complexity for both queries" do
      complexity = reduce_multiplex_result.first
      assert_equal 8, complexity
    end

    describe "abstract type" do
      let(:query_string) {%|
        query Edible {
          allEdible {
            origin
            fatContent
          }
        }
      |}
      it "sums complexity for both queries" do
        complexity = reduce_multiplex_result.first
        assert_equal 6, complexity
      end
    end
  end

  describe "custom complexities" do
    class CustomComplexitySchema < GraphQL::Schema
      module ComplexityInterface
        include GraphQL::Schema::Interface
        field :value, Int
      end

      class SingleComplexity < GraphQL::Schema::Object
        field :value, Int, complexity: 0.1
        field :complexity, SingleComplexity do
          argument :int_value, Int, required: false
          complexity(->(ctx, args, child_complexity) { args[:int_value] + child_complexity })
        end
        implements ComplexityInterface
      end

      class DoubleComplexity < GraphQL::Schema::Object
        field :value, Int, complexity: 4
        implements ComplexityInterface
      end

      class Query < GraphQL::Schema::Object
        field :complexity, SingleComplexity do
          argument :int_value, Int, required: false, prepare: ->(val, ctx) {
            if ctx[:raise_prepare_error]
              raise GraphQL::ExecutionError, "Boom"
            else
              val
            end
          }
          complexity ->(ctx, args, child_complexity) { args[:int_value] + child_complexity }
        end

        def complexity(int_value:)
          { value: int_value }
        end

        field :inner_complexity, ComplexityInterface do
          argument :value, Int, required: false
        end
      end

      query(Query)
      orphan_types(DoubleComplexity)
      complexity_cost_calculation_mode(:future)

      module CustomIntrospection
        class DynamicFields < GraphQL::Introspection::DynamicFields
          field :__typename, String, complexity: 100
        end

        class EntryPoints < GraphQL::Introspection::EntryPoints
          class CustomIntrospectionField < GraphQL::Schema::Field
            def calculate_complexity(query:, nodes:, child_complexity:)
              child_complexity + 0.6
            end
          end
          field_class CustomIntrospectionField
          field :__schema, GraphQL::Schema::LateBoundType.new("__Schema")
        end
      end

      introspection(CustomIntrospection)
    end

    let(:query) { GraphQL::Query.new(complexity_schema, query_string, context: query_context) }
    let(:complexity_schema) { CustomComplexitySchema }
    let(:query_string) {%|
      {
        a: complexity(intValue: 3) { value }
        b: complexity(intValue: 6) {
          value
          complexity(intValue: 1) {
            value
          }
        }
      }
    |}

    it "sums the complexity" do
      complexity = reduce_result.first
      # 10 from `complexity`, `0.3` from `value`
      assert_equal 10.3, complexity
    end

    describe "introspection" do
      let(:query_string) { "{ __typename __schema { queryType } }"}

      it "does custom complexity for introspection" do
        complexity = reduce_result.first
        # 100 + 1 + 0.6
        assert_equal 101.6, complexity
      end
    end

    describe "same field on multiple types" do
      let(:query_string) {%|
      {
        innerComplexity(intValue: 2) {
          ... on SingleComplexity { value }
          ... on DoubleComplexity { value }
        }
      }
      |}

      it "picks them max for those fields" do
        complexity = reduce_result.first
        # 1 for innerComplexity + 4 for DoubleComplexity.value
        assert_equal 5, complexity
      end
    end

    describe "when prepare raises an error" do
      let(:query_string) { "{ complexity(intValue: 3) { value } }"}
      let(:query_context) { { raise_prepare_error: true } }

      it "handles it nicely" do
        result = query.result
        assert_equal ["Boom"], result["errors"].map { |e| e["message"] }
        complexity = reduce_result.first
        assert_equal 0.1, complexity
      end
    end
  end

  describe "custom complexities by complexity_for(...)" do
    class CustomComplexityByMethodSchema < GraphQL::Schema
      module ComplexityInterface
        include GraphQL::Schema::Interface
        field :value, Int
      end

      class SingleComplexity < GraphQL::Schema::Object
        field :value, Int, complexity: 0.1
        field :complexity, SingleComplexity do
          argument :int_value, Int, required: false

          def complexity_for(query:, child_complexity:, lookahead:)
            lookahead.arguments[:int_value] + child_complexity
          end
        end
        implements ComplexityInterface
      end

      class ComplexityFourField < GraphQL::Schema::Field
        def complexity_for(query:, lookahead:, child_complexity:)
          4
        end
      end

      class DoubleComplexity < GraphQL::Schema::Object
        field_class ComplexityFourField
        field :value, Int
        implements ComplexityInterface
      end

      class Thing < GraphQL::Schema::Object
        field :name, String
      end

      class CustomThingConnection < GraphQL::Types::Relay::BaseConnection
        edge_type Thing.edge_type
        field :something_special, String, complexity: 3
      end

      class Query < GraphQL::Schema::Object
        field :complexity, SingleComplexity do
          argument :int_value, Int, required: false
          def complexity_for(query:, child_complexity:, lookahead:)
            lookahead.arguments[:int_value] + child_complexity
          end
        end

        field :inner_complexity, ComplexityInterface do
          argument :value, Int, required: false
        end

        field :things, Thing.connection_type, max_page_size: 100 do
          argument :count, Int, validates: { numericality: { less_than: 50 } }
        end

        def things(count:)
          count.times.map {|t| {name: t.to_s}}
        end

        class ThingsCustom < GraphQL::Schema::Resolver
          type CustomThingConnection, null: false
          complexity 100

          def resolve
            5.times { |t| { name: "Thing #{t}" } }
          end
        end

        field :things_custom, resolver: ThingsCustom
      end

      query(Query)
      orphan_types(DoubleComplexity)
      complexity_cost_calculation_mode(:future)
    end

    let(:query) { GraphQL::Query.new(complexity_schema, query_string) }
    let(:complexity_schema) { CustomComplexityByMethodSchema }
    let(:query_string) {%|
      {
        a: complexity(intValue: 3) { value }
        b: complexity(intValue: 6) {
          value
          complexity(intValue: 1) {
            value
          }
        }
      }
    |}

    it "inherits complexity_cost_calculation_mode" do
      schema = Class.new(CustomComplexityByMethodSchema)
      assert_equal CustomComplexityByMethodSchema.complexity_cost_calculation_mode, schema.complexity_cost_calculation_mode
    end

    it "sums the complexity" do
      complexity = reduce_result.first
      # 10 from `complexity`, `0.3` from `value`
      assert_equal 10.3, complexity
    end

    describe "same field on multiple types" do
      let(:query_string) {%|
      {
        innerComplexity(value: 2) {
          ... on SingleComplexity { value }
          ... on DoubleComplexity { value }
        }
      }
      |}

      it "picks them max for those fields" do
        complexity = reduce_result.first
        # 1 for innerComplexity + 4 for DoubleComplexity.value
        assert_equal 5, complexity
      end
    end

    describe "when the query fails validation" do
      let(:query_string) {%|
      {
        things(count: 200, first: 5) {
          nodes { name }
        }
      }
      |}
      it "handles the error" do
        res = GraphQL::Query.new(complexity_schema, query_string).result
        assert_equal ["count must be less than 50"], res["errors"].map { |e| e["message"] }
        assert_equal [2], reduce_result, "It still counts the child complexity"
      end
    end

    describe "when connection fields have custom complexity" do
      let(:query_string) { "{ thingsCustom(first: 2) { somethingSpecial nodes { name } } }"}

      it "uses the custom configured value" do
        complexity = reduce_result.first
        assert_equal 106, complexity
      end
    end
  end

  describe "field_complexity hook" do
    class CustomComplexityAnalyzer < GraphQL::Analysis::QueryComplexity
      def initialize(query)
        super
        @field_complexities_by_query = {}
      end

      def result
        super
        @field_complexities_by_query[@query]
      end

      private

      def field_complexity(scoped_type_complexity, max_complexity:, child_complexity:)
        @field_complexities_by_query[scoped_type_complexity.query] ||= {}
        @field_complexities_by_query[scoped_type_complexity.query][scoped_type_complexity.response_path] = {
          max_complexity: max_complexity,
          child_complexity: child_complexity,
        }
      end
    end

    let(:reduce_result) { GraphQL::Analysis.analyze_query(query, [CustomComplexityAnalyzer]) }

    let(:query_string) {%|
    {
      cheese {
        id
      }

      cheese {
        id
        flavor
      }
    }
    |}
    it "gets called for each field with complexity data" do
      field_complexities = reduce_result.first

      assert_equal({
        ['cheese', 'id'] => { max_complexity: 1, child_complexity: 0 },
        ['cheese', 'flavor'] => { max_complexity: 1, child_complexity: 0 },
        ['cheese'] => { max_complexity: 3, child_complexity: 2 },
      }, field_complexities)
    end
  end

  describe "maximum of possible scopes regardless of selection order" do
    class MaxOfPossibleScopes < GraphQL::Schema
      class Cheese < GraphQL::Schema::Object
        field :kind, String
      end

      module Producer
        include GraphQL::Schema::Interface
        field :cheese, Cheese, complexity: 5
        field :name, String, complexity: 5
      end

      class Farm < GraphQL::Schema::Object
        implements Producer
        field :cheese, Cheese, complexity: 10
        field :name, String, complexity: 10
      end

      class Entity < GraphQL::Schema::Union
        possible_types Farm
      end

      class Query < GraphQL::Schema::Object
        field :entity, Entity, fallback_value: nil, resolve_static: true

        def self.entity(ctx)
          nil
        end
      end

      def self.resolve_type
        Farm
      end

      def self.cost(query_string_or_query)
        query = if query_string_or_query.is_a?(String)
          GraphQL::Query.new(self, query_string_or_query)
        else
          query_string_or_query
        end

        GraphQL::Analysis::AST.analyze_query(
          query,
          [GraphQL::Analysis::AST::QueryComplexity],
        ).first
      end

      query(Query)
    end

    describe "in :future mode" do
      let(:schema) { Class.new(MaxOfPossibleScopes) { complexity_cost_calculation_mode(:future) }}
      it "uses maximum of merged composite fields, regardless of selection order" do
        a = schema.cost(%|
          {
            entity {
              ...on Producer { cheese { kind } }
              ...on Farm { cheese { kind } }
            }
          }
        |)

        b = schema.cost(%|
          {
            entity {
              ...on Farm { cheese { kind } }
              ...on Producer { cheese { kind } }
            }
          }
        |)

        assert_equal 0, a - b
      end

      it "uses maximum of merged leaf fields, regardless of selection order" do
        a = schema.cost(%|
          {
            entity {
              ...on Producer { name }
              ...on Farm { name }
            }
          }
        |)

        b = schema.cost(%|
          {
            entity {
              ...on Farm { name }
              ...on Producer { name }
            }
          }
        |)

        assert_equal 0, a - b
      end
    end

    describe "in :legacy mode" do
      let(:schema) { Class.new(MaxOfPossibleScopes) { complexity_cost_calculation_mode(:legacy) }}
      it "uses the last of merged composite fields" do
        a = schema.cost(%|
          {
            entity {
              ...on Producer { cheese { kind } }
              ...on Farm { cheese { kind } }
            }
          }
        |)

        b = schema.cost(%|
          {
            entity {
              ...on Farm { cheese { kind } }
              ...on Producer { cheese { kind } }
            }
          }
        |)

        assert_equal 5, a - b
      end

      it "uses the last-occurring leaf field" do
        a = schema.cost(%|
          {
            entity {
              ...on Producer { name }
              ...on Farm { name }
            }
          }
        |)

        b = schema.cost(%|
          {
            entity {
              ...on Farm { name }
              ...on Producer { name }
            }
          }
        |)

        assert_equal 5, a - b
      end
    end

    describe "In dynamic mode with :compare" do
      let(:schema) {
        Class.new(MaxOfPossibleScopes) do
          def self.complexity_cost_calculation_mode_for(context)
            :compare
          end

          def self.legacy_complexity_cost_calculation_mismatch(query, future_cpx, legacy_cpx)
            query.context.response_extensions["complexity_warning"] = {
              "current" => legacy_cpx,
              "future" => future_cpx
            }
            1003
          end
        end
      }
      it "calls the handler and uses the returned value" do
        query = GraphQL::Query.new(schema, %|
          {
            entity {
              ...on Producer { cheese { kind } }
              ...on Farm { cheese { kind } }
            }
          }
        |)
        a = schema.cost(query)
        assert_equal 12, a
        refute query.result.to_h.key?("extensions")

        queryb = GraphQL::Query.new(schema, %|
          {
            entity {
              ...on Farm { cheese { kind } }
              ...on Producer { cheese { kind } }
            }
          }
        |)
        b = schema.cost(queryb)
        assert_equal 1003, b
        assert_equal({"complexity_warning" => {"current" => 7, "future" => 12}}, queryb.result.to_h["extensions"])
      end

      it "calls the custom handler when leaf fields don't match" do
        a = schema.cost(%|
          {
            entity {
              ...on Producer { name }
              ...on Farm { name }
            }
          }
        |)
        assert_equal 11, a

        b = schema.cost(%|
          {
            entity {
              ...on Farm { name }
              ...on Producer { name }
            }
          }
        |)
        assert_equal 1003, b
      end
    end

    describe "when enforcing max_complexity" do
      { future: 12, legacy: 7, compare: 1003, nil => 7 }.each do |mode, expected_cost|
        describe "with mode #{mode.inspect}" do
          let(:schema) do
            Class.new(MaxOfPossibleScopes) do
              complexity_cost_calculation_mode(mode)

              def self.legacy_complexity_cost_calculation_mismatch(subject, future_cost, legacy_cost)
                subject.context[:complexity_mismatch] = [future_cost, legacy_cost]
                1003
              end
            end
          end
          let(:query_string) { "{ entity { ...on Farm { cheese { kind } } ...on Producer { cheese { kind } } } }" }

          it "uses the reported cost for the query limit" do
            query = GraphQL::Query.new(schema, query_string, max_complexity: 10)
            results = GraphQL::Analysis.analyze_query(query, [GraphQL::Analysis::QueryComplexity, GraphQL::Analysis::MaxQueryComplexity])

            assert_equal expected_cost, results.first
            expected_errors = expected_cost > 10 ? ["Query has complexity of #{expected_cost}, which exceeds max complexity of 10"] : []
            assert_equal expected_errors, results.drop(1).compact.map(&:message)
            if mode == :compare
              assert_equal [12, 7], query.context[:complexity_mismatch]
            end
          end

          it "uses the configured mode for the multiplex limit" do
            queries = Array.new(2) { GraphQL::Query.new(schema, query_string) }
            multiplex = GraphQL::Execution::Multiplex.new(schema: schema, queries: queries, context: {}, max_complexity: 20)
            GraphQL::Analysis.analyze_multiplex(multiplex, [GraphQL::Analysis::MaxQueryComplexity])

            total_cost = mode == :compare ? expected_cost : expected_cost * 2
            expected_errors = total_cost > 20 ? ["Query has complexity of #{total_cost}, which exceeds max complexity of 20"] : []
            queries.each do |query|
              assert_equal expected_errors, query.analysis_errors.map(&:message)
            end
            if mode == :compare
              assert_equal [24, 14], multiplex.context[:complexity_mismatch]
            end
          end
        end
      end
    end

    describe "without a mode setting" do
      it "warns, and invalid mismatched scope types will still compute without error" do
        cost = nil

        stdout, _stderr = capture_io do
          cost = MaxOfPossibleScopes.cost(%|
            {
              entity {
                ...on Farm { cheese { kind } }
                ...on Producer { cheese: name }
              }
            }
          |)
        end

        assert_equal 12, cost

        assert_includes stdout, "GraphQL-Ruby's complexity cost system is getting some \"breaking fixes\" in a future version. See the migration notes at https://graphql-ruby.org/api-doc/#{GraphQL::VERSION}/GraphQL/Schema.html#complexity_cost_calculation_mode_for-class_method

To opt into the future behavior, configure your schema (MaxOfPossibleScopes) with:

  complexity_cost_calculation_mode(:future) # or `:legacy`, `:compare`"
      end

      it "uses legacy mode" do
        cost = nil
        assert_nil MaxOfPossibleScopes.complexity_cost_calculation_mode
        stdout, _stderr = capture_io do
          cost = MaxOfPossibleScopes.cost(%|
            {
              entity {
                ...on Farm { name }
                ...on Producer { name }
              }
            }
          |)
        end
        puts stdout

        assert_equal 6, cost

        assert_includes stdout, "GraphQL-Ruby's complexity cost system is getting some \"breaking fixes\" in a future version. See the migration notes at https://graphql-ruby.org/api-doc/#{GraphQL::VERSION}/GraphQL/Schema.html#complexity_cost_calculation_mode_for-class_method

To opt into the future behavior, configure your schema (MaxOfPossibleScopes) with:

  complexity_cost_calculation_mode(:future) # or `:legacy`, `:compare`"
      end
    end
  end

  describe "nested fields on an abstract type with many possible types" do
    module SelfReferencingNode
      include GraphQL::Schema::Interface
      field :name, String
      field :owner, SelfReferencingNode

      def self.resolve_type(_obj, _ctx)
        raise "Not used in this test"
      end
    end

    class SelfReferencingSchema < GraphQL::Schema
      class Query < GraphQL::Schema::Object
        field :node, SelfReferencingNode
      end

      query(Query)
      20.times do |i|
        orphan_types(Class.new(GraphQL::Schema::Object) {
          graphql_name("SelfReferencingImpl#{i}")
          implements(SelfReferencingNode)
        })
      end
    end

    class CountingQueryComplexity < GraphQL::Analysis::QueryComplexity
      def initialize(query)
        super
        @field_complexity_calls = 0
      end

      def field_complexity(scoped_type_complexity, max_complexity:, child_complexity: nil)
        @field_complexity_calls += 1
      end

      def result
        [super, @field_complexity_calls]
      end
    end

    [:future, :legacy].each do |mode|
      it "calculates shared selections once per level, not once per possible type (#{mode})" do
        depth = 10
        query_string = "{ node #{"{ owner " * depth}{ name }#{" }" * depth} }"
        mode_schema = Class.new(SelfReferencingSchema) { complexity_cost_calculation_mode(mode) }
        query = GraphQL::Query.new(mode_schema, query_string)
        complexity, field_complexity_calls = GraphQL::Analysis.analyze_query(query, [CountingQueryComplexity]).first
        assert_equal depth + 2, complexity
        assert_equal depth + 2, field_complexity_calls
      end
    end
  end
end
