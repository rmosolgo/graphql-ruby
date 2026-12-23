# frozen_string_literal: true
# Run with bundle exec ruby -Ilib benchmark/prepare_object_step.rb
require "graphql"
require "memory_profiler"

class PreparationSchema < GraphQL::Schema
  class Item < GraphQL::Schema::Object
    25.times { |i| field :"v#{i}", Integer, hash_key: :value }
  end

  class Query < GraphQL::Schema::Object
    field :items, [Item], scope: false, hash_key: :items
  end

  query(Query)
  use GraphQL::Execution::Next
end

class LazyPreparationSchema < PreparationSchema
  lazy_resolve(Proc, :call)
end

document = GraphQL.parse("{ items { #{25.times.map { |i| "v#{i}" }.join(" ")} } }")
root = { items: Array.new(1_000) { |i| { value: i } } }
[PreparationSchema, LazyPreparationSchema].each do |schema|
  run = -> { schema.execute_next(document: document, root_value: root, validate: false).to_h }
  result = run.call
  raise "Unexpected result" unless result == schema.execute(document: document, root_value: root, validate: false).to_h &&
    result.dig("data", "items", 999, "v24") == 999

  report = MemoryProfiler.report { run.call }
  steps = report.allocated_objects_by_class.find { |entry| entry[:data] == "GraphQL::Execution::PrepareObjectStep" }
  puts "#{schema}: #{steps ? steps[:count] : 0} PrepareObjectSteps, #{report.total_allocated} objects, #{report.total_allocated_memsize} bytes"
end
