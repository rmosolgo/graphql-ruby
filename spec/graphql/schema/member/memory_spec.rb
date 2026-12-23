# frozen_string_literal: true
require "spec_helper"

describe "Schema member memory" do
  class MemoryField < GraphQL::Schema::Field
    argument_class GraphQL::Schema::Argument
  end

  def build_field(**options)
    MemoryField.new(name: "f", type: String, owner: nil, **options)
  end

  it "doesn't share uncommon options between a field and its copy" do
    field = build_field(comment: "original", trace: true)
    copy = field.dup
    copy.comment("changed")
    copy.dynamic_introspection = true

    assert_equal "original", field.comment
    assert_equal false, field.dynamic_introspection
    assert_equal "changed", copy.comment
    assert_equal true, copy.dynamic_introspection
    assert_equal true, copy.trace
  end

  it "keeps explicit nil and false values distinct from unconfigured ones" do
    assert_equal false, build_field(trace: false).trace
    assert_nil build_field.trace
    assert_equal false, build_field(broadcastable: false).broadcastable?
    assert_nil build_field.broadcastable?
    assert_equal false, build_field.relay_node_field
    assert_equal true, build_field(relay_nodes_field: true).relay_nodes_field
  end

  it "shares empty options for scope extensions and type memberships" do
    field = MemoryField.new(name: "f", type: [String], owner: nil, extensions: [GraphQL::Schema::FieldExtension])
    scope_extension, custom_extension = field.extensions
    assert_instance_of GraphQL::Schema::Field::ScopeExtension, scope_extension
    assert_same GraphQL::EmptyObjects::EMPTY_HASH, scope_extension.options
    assert_equal({}, custom_extension.options)
    refute custom_extension.options.frozen?

    membership = GraphQL::Schema::TypeMembership.new(nil, nil)
    assert_same GraphQL::EmptyObjects::EMPTY_HASH, membership.options
  end

  it "keeps fields small enough for a 320-byte slot, with room for subclasses" do
    assert_operator build_field.instance_variables.size, :<=, 34
  end
end
