# frozen_string_literal: true
require "spec_helper"

describe GraphQL::Types::Relay::BaseEdge do
  module NonNullableDummy
    class NonNullableNode < GraphQL::Schema::Object
      field :some_field, String
    end

    class NonNullableNodeEdgeType < GraphQL::Types::Relay::BaseEdge
      node_type(NonNullableNode, null: false)
    end

    class NonNullableNodeClassOverrideEdgeType < GraphQL::Types::Relay::BaseEdge
      node_nullable(false)
    end

    class NonNullableNodeEdgeConnectionType < GraphQL::Types::Relay::BaseConnection
      edge_type(NonNullableNodeEdgeType, nodes_field: false)
    end

    class Query < GraphQL::Schema::Object
      field :connection, NonNullableNodeEdgeConnectionType, null: false
    end

    class Schema < GraphQL::Schema
      query Query
    end
  end

  it "runs the introspection query and the result contains a edge field that has non-nullable node" do
    res = NonNullableDummy::Schema.execute(GraphQL::Introspection::INTROSPECTION_QUERY)
    assert res
    edge_type = res["data"]["__schema"]["types"].find { |t| t["name"] == "NonNullableNodeEdge" }
    node_field = edge_type["fields"].find { |f| f["name"] == "node" }
    assert_equal "NON_NULL", node_field["type"]["kind"]
    assert_equal "NonNullableNode", node_field["type"]["ofType"]["name"]
  end

  it "supports class-level node_nullable config" do
    assert_equal false, NonNullableDummy::NonNullableNodeClassOverrideEdgeType.node_nullable
  end

  it "Supports extra kwargs for node field" do
    extension = Class.new(GraphQL::Schema::FieldExtension)
    connection = Class.new(GraphQL::Types::Relay::BaseEdge) do
      node_type(GraphQL::Schema::Object, field_options: { extensions: [extension] })
    end

    field = connection.fields["node"]
    assert_equal 1, field.extensions.size
    assert_instance_of extension, field.extensions.first
  end

  it "is a default relay type" do
    edge_type = NonNullableDummy::Schema.get_type("NonNullableNodeEdge")
    assert_equal true, edge_type.default_relay?
    assert_equal true, GraphQL::Types::Relay::BaseEdge.default_relay?
  end

  describe "authorization" do
    module EdgeAuthorization
      class Thing < GraphQL::Schema::Object
        field :name, String, hash_key: :name
      end

      class CheckedThingEdge < GraphQL::Types::Relay::BaseEdge
        node_type(Thing)

        def self.authorized?(edge, context)
          context[:checked_edges] << edge.node[:name]
          edge.node[:name] != "hidden"
        end
      end

      class CheckedThingConnection < GraphQL::Types::Relay::BaseConnection
        edge_type(CheckedThingEdge)
      end

      class Query < GraphQL::Schema::Object
        field :checked_things, CheckedThingConnection, hash_key: :things
        field :things, Thing.connection_type, hash_key: :things
      end

      module AuthorizedTypesTrace
        def begin_authorized(type, object, context)
          context[:authorized_types] << type.graphql_name
          super
        end
      end

      class Schema < GraphQL::Schema
        query(Query)
        trace_with(AuthorizedTypesTrace)
      end
    end

    def exec_edge_authorization(query_str)
      context = { checked_edges: [], authorized_types: [] }
      root_value = { things: [{ name: "a" }, { name: "hidden" }, { name: "c" }] }
      [EdgeAuthorization::Schema.execute(query_str, root_value: root_value, context: context).to_h, context]
    end

    it "calls authorized? when an edge class implements it" do
      result, context = exec_edge_authorization("{ checkedThings { edges { node { name } } } }")
      expected_edges = [{ "node" => { "name" => "a" } }, nil, { "node" => { "name" => "c" } }]
      assert_equal({ "data" => { "checkedThings" => { "edges" => expected_edges } } }, result)
      assert_equal ["a", "hidden", "c"], context[:checked_edges]
      assert_equal 3, context[:authorized_types].count("CheckedThingEdge")
    end

    it "returns edges of types which don't implement authorized?" do
      result, context = exec_edge_authorization("{ things { edges { cursor node { name } } nodes { name } } }")
      assert_equal ["a", "hidden", "c"], result["data"]["things"]["edges"].map { |e| e["node"]["name"] }
      assert_equal ["MQ", "Mg", "Mw"], result["data"]["things"]["edges"].map { |e| e["cursor"] }
      assert_equal ["a", "hidden", "c"], result["data"]["things"]["nodes"].map { |n| n["name"] }
      # The built-in `authorized?` methods always return true, so the new runtime doesn't call them.
      expected_types = if_exec_next([], ["Query", "ThingConnection", "ThingEdge", "Thing", "ThingEdge", "Thing", "ThingEdge", "Thing", "Thing", "Thing", "Thing"])
      assert_equal expected_types, context[:authorized_types]
    end
  end
end
